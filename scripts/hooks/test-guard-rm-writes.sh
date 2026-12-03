#!/usr/bin/env bash
# Tests for guard-rm-writes.sh. Mode 1 (every session): a raw Edit/Write or a
# Bash redirect/tee/cp/mv/sed -i onto a release authority file is denied, and
# the Jira CLI's `release` op is the sanctioned writer. Mode 2
# (HIMMEL_RELEASE_MANAGER=1, exported by headed-arm-worker.sh --profile
# release-manager): the release manager's Jira, git/gh, file and MCP fence,
# failing closed.
#
# Usage: bash scripts/hooks/test-guard-rm-writes.sh
#
# Platform guard: any POSIX bash 3.2+. Pure bash + jq over a temp sandbox; the
# release-manager lane (headed-arm-worker.sh) is Linux-only.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-rm-writes.sh"

BASH_ABS=$(command -v bash)
[ -n "$BASH_ABS" ] || { echo "FATAL: cannot resolve bash on PATH" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rm-guard-test.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 1; }
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

FAKE_HOME="$TMP/home"
ROOT="$TMP/handovers"
REL="$ROOT/u/himmel/release/R113"
mkdir -p "$FAKE_HOME/.config/himmel/release" "$REL/proposals" "$ROOT/u/himmel/release/R200" "$TMP/repo"
RM_DOC="$ROOT/u/himmel/PROJ-1-rm-2026-10-21.md"
JIRA='node /repo/scripts/jira/dist/index.js'
# The session scratchpad lives under /tmp/claude-<uid>.
TMP_SCRATCH="/tmp/claude-$(id -u)"
mkdir -p "$TMP_SCRATCH"
chmod 700 "$TMP_SCRATCH"

pass=0
fail=0

# check <label> <want rc> <payload> <env...> — runs the hook under env.
check() {
    local label="$1" want="$2" payload="$3" got
    shift 3
    printf '%s' "$payload" | env -u HIMMEL_RELEASE_MANAGER -u HIMMEL_RM_DOC -u HIMMEL_RM_RELEASE -u HIMMEL_SIGNER \
        HOME="$FAKE_HOME" HANDOVER_DIR="$ROOT" "$@" "$BASH_ABS" "$HOOK" >/dev/null 2>&1
    got=$?
    if [ "$got" = "$want" ]; then
        echo "ok   $label (rc=$got)"; pass=$((pass + 1))
    else
        echo "FAIL $label — expected rc=$want, got rc=$got"; fail=$((fail + 1))
    fi
}
# rm <label> <want> <payload> — the release-manager session (mode 2).
rm_row() { check "rm: $1" "$2" "$3" HIMMEL_RELEASE_MANAGER=1 HIMMEL_RM_DOC="$RM_DOC" HIMMEL_RM_RELEASE=R113; }
# any <label> <want> <payload> — an ordinary session (mode 1 only).
any_row() { check "any session: $1" "$2" "$3" PATH="$PATH"; }

bash_payload() { jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}'; }
file_payload() { jq -nc --arg t "$1" --arg p "$2" '{tool_name:$t, tool_input:{file_path:$p}}'; }
mcp_payload() { jq -nc --arg t "$1" '{tool_name:$t, tool_input:{}}'; }

# --- mode 2: denied ---
rm_row "jira create" 2 "$(bash_payload "$JIRA create --type Task --title x")"
rm_row "release operator" 2 "$(bash_payload "$JIRA release operator R113 --decision 1 --keys PROJ-1 --op add")"
rm_row "release request" 2 "$(bash_payload "$JIRA release request R113 --verb INTAKE --key PROJ-1")"
rm_row "edit --add-labels folded" 2 "$(bash_payload "$JIRA edit PROJ-1 --add-labels folded")"
rm_row "edit --add-labels backlog,folded" 2 "$(bash_payload "$JIRA edit PROJ-1 --add-labels backlog,folded")"
rm_row "edit --labels x" 2 "$(bash_payload "$JIRA edit PROJ-1 --labels x")"
rm_row "edit --add-labels backlog --fix-version v1.1.3" 2 "$(bash_payload "$JIRA edit PROJ-1 --add-labels backlog --fix-version v1.1.3")"
rm_row "edit --add-fix-version" 2 "$(bash_payload "$JIRA edit PROJ-1 --add-fix-version v1.1.3")"
rm_row "transition" 2 "$(bash_payload "$JIRA transition PROJ-1 Done")"
rm_row "fix-version" 2 "$(bash_payload "$JIRA fix-version PROJ-1 v1.1.3")"
rm_row "edit-batch" 2 "$(bash_payload "$JIRA edit-batch --file x.json")"
rm_row "link" 2 "$(bash_payload "$JIRA link PROJ-1 PROJ-2")"
rm_row "assign" 2 "$(bash_payload "$JIRA assign PROJ-1 me")"
rm_row "delete" 2 "$(bash_payload "$JIRA delete PROJ-1")"
rm_row "version-release" 2 "$(bash_payload "$JIRA version-release v1.1.3")"
rm_row "version-edit --name" 2 "$(bash_payload "$JIRA version-edit v1.1.3 --name v9.9.9")"
rm_row "comment without --comment-file" 2 "$(bash_payload "$JIRA comment PROJ-1 'inline text'")"
rm_row "comment --adf-file" 2 "$(bash_payload "$JIRA comment PROJ-1 --comment-file c.md --adf-file a.json")"
rm_row "the global jira shim, create" 2 "$(bash_payload 'jira create --type Task --title x')"
rm_row "a second jira call writes" 2 "$(bash_payload "$JIRA get PROJ-1 && $JIRA create --title x")"
rm_row "release state of another release" 2 "$(bash_payload "$JIRA release state R200 --json")"
rm_row "release rule of another release" 2 "$(bash_payload "$JIRA release rule R200 --req Q-R200-0001 --outcome ADMIT")"
rm_row "release claim of another release" 2 "$(bash_payload "$JIRA release claim R200")"
rm_row "release apply of another release" 2 "$(bash_payload "$JIRA release apply R200 R-R200-0001")"
rm_row "release lease acquire of another release" 2 "$(bash_payload "$JIRA release lease acquire R200")"
rm_row "release state with no release" 2 "$(bash_payload "$JIRA release state")"
rm_row "gh release upload --clobber" 2 "$(bash_payload 'gh release upload v1.1.3 dist.tgz --clobber')"
rm_row "gh release uplo\\ad escaped verb" 2 "$(bash_payload 'gh release uplo\ad v1.1.3 dist.tgz --clobber')"
rm_row "gh release up<backslash-newline>load continued verb" 2 "$(bash_payload $'gh release up\\\nload v1.1.3 dist.tgz --clobber')"
rm_row "even backslashes before a newline stay a separator" 2 "$(bash_payload $'echo a\\\\\ngh release upload v1.1.3 dist.tgz')"
rm_row "worker-jira-status" 2 "$(bash_payload 'bash scripts/handover/chief-kit/worker-jira-status.sh PROJ-1 Done')"
rm_row "git commit" 2 "$(bash_payload 'git commit -m x')"
rm_row "git push" 2 "$(bash_payload 'git push origin HEAD')"
rm_row "gh pr create" 2 "$(bash_payload 'gh pr create --title x')"
rm_row "gh api -X POST" 2 "$(bash_payload 'gh api -X POST repos/o/r/issues')"
rm_row "worker-pr-open" 2 "$(bash_payload 'bash scripts/lanes/worker-pr-open.sh t b')"
rm_row "merge-on-green" 2 "$(bash_payload 'bash scripts/handover/merge-on-green.sh')"
rm_row "go.sh through chief-kit" 2 "$(bash_payload 'bash scripts/handover/chief-kit/go.sh 1 abc')"
rm_row "inbox-send" 2 "$(bash_payload 'bash scripts/handover/inbox-send.sh x')"
rm_row "quote-spliced merge-on-green" 2 "$(bash_payload 'bash scripts/handover/merge-on-gr""een.sh')"
rm_row "quote-spliced worker-jira-status" 2 "$(bash_payload "bash scripts/handover/chief-kit/worker-jira-''status.sh PROJ-1 Done")"
rm_row "unsetting the marker" 2 "$(bash_payload 'unset HIMMEL_RELEASE_MANAGER; true')"
rm_row "an Edit of rulings.jsonl" 2 "$(file_payload Edit "$REL/rulings.jsonl")"
rm_row "an Edit of another worker's doc" 2 "$(file_payload Edit "$ROOT/u/himmel/PROJ-2-other-2026-10-21.md")"
rm_row "a status file of another release" 2 "$(file_payload Write "$ROOT/u/himmel/release/R200/status-1.md")"
rm_row "a repo file" 2 "$(file_payload Write "$TMP/repo/x.sh")"
rm_row "a relative path" 2 "$(file_payload Write "x.md")"
rm_row "a '..' segment" 2 "$(file_payload Write "$REL/proposals/../rulings.jsonl")"
rm_row "mcp__x__create_issue" 2 "$(mcp_payload 'mcp__x__create_issue')"
rm_row "mcp__atlassian__editJiraIssue" 2 "$(mcp_payload 'mcp__atlassian__editJiraIssue')"
rm_row "an unparseable payload" 2 "not json"

# --- mode 2: allowed ---
rm_row "release rule" 0 "$(bash_payload "$JIRA release rule R113 --req Q-R113-0001 --outcome ADMIT")"
rm_row "release state" 0 "$(bash_payload "JIRA_PROJECT_KEY=HIMMEL $JIRA release state R113 --json")"
rm_row "release claim / apply / lease" 0 "$(bash_payload "$JIRA release claim R113 && $JIRA release apply R113 R-R113-0001 && $JIRA release lease acquire R113")"
rm_row "edit --add-labels backlog" 0 "$(bash_payload "$JIRA edit PROJ-1 --add-labels backlog")"
rm_row "edit --remove-labels needs-placement,scope-ci" 0 "$(bash_payload "$JIRA edit PROJ-1 --remove-labels needs-placement,scope-ci")"
rm_row "edit --add-labels=deferred" 0 "$(bash_payload "$JIRA edit PROJ-1 --add-labels=deferred")"
rm_row "comment --comment-file" 0 "$(bash_payload "$JIRA comment PROJ-1 --comment-file /tmp/c.md")"
rm_row "version-edit --description" 0 "$(bash_payload "$JIRA version-edit v1.1.3 --description frozen")"
rm_row "jira reads" 0 "$(bash_payload "$JIRA get PROJ-1; $JIRA list --jql x; $JIRA comments PROJ-1; $JIRA links PROJ-1; $JIRA mirror sync; $JIRA versions; $JIRA transitions PROJ-1")"
rm_row "git log" 0 "$(bash_payload 'git log -1 --format=%H')"
rm_row "gh pr view" 0 "$(bash_payload 'gh pr view 12 --json state')"
rm_row "append-results" 0 "$(bash_payload "bash scripts/handover/chief-kit/append-results.sh $RM_DOC 'LIVE x'")"
rm_row "an Edit of HIMMEL_RM_DOC" 0 "$(file_payload Edit "$RM_DOC")"
rm_row "a Write of its RM-HANDOFF sibling" 0 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-rm-2026-10-21-RM-HANDOFF.md")"
rm_row "status / burndown / ready / proposals" 0 "$(file_payload Write "$REL/status-3.md")"
rm_row "burndown.md" 0 "$(file_payload Write "$REL/burndown.md")"
rm_row "ready-<sha>.md" 0 "$(file_payload Write "$REL/ready-abc123.md")"
rm_row "proposals/" 0 "$(file_payload Write "$REL/proposals/v1.1.4-baseline.md")"
rm_row "the session scratchpad" 0 "$(file_payload Write "$TMP_SCRATCH/rm-guard-test-$$.md")"
rm_row "qmd MCP" 0 "$(mcp_payload 'mcp__qmd__query')"
rm_row "a read-shaped MCP tool" 0 "$(mcp_payload 'mcp__context7__query-docs')"

# --- mode 1 (no env): denied ---
any_row "an Edit of .../release/R113/rulings.jsonl" 2 "$(file_payload Edit "$REL/rulings.jsonl")"
any_row "a Write of a baseline" 2 "$(file_payload Write "$REL/baseline-v1.1.3-g1.json")"
any_row "a Write of the release key" 2 "$(file_payload Write "$FAKE_HOME/.config/himmel/release/R113.key")"
any_row "a MultiEdit of release.json" 2 "$(file_payload MultiEdit "$REL/release.json")"
any_row "echo x > .../lease.json" 2 "$(bash_payload "echo x > $REL/lease.json")"
any_row "echo x >> .../events.jsonl" 2 "$(bash_payload "echo x >>$REL/events.jsonl")"
any_row "tee onto requests.jsonl" 2 "$(bash_payload "echo x | tee -a $REL/requests.jsonl")"
any_row "cp onto operator.jsonl" 2 "$(bash_payload "cp /tmp/x $REL/operator.jsonl")"
any_row "mv onto ~/.config/himmel/release" 2 "$(bash_payload 'mv /tmp/k ~/.config/himmel/release/R113.key')"
# gnu-ok: payload text for the hook, never run.
any_row "sed -i on rulings.jsonl" 2 "$(bash_payload "sed -i 's/a/b/' $REL/rulings.jsonl")"
any_row "cp into a release state directory" 2 "$(bash_payload "cp /tmp/release.json $REL/")"
any_row "cp -t into a release state directory" 2 "$(bash_payload "cp -t $REL /tmp/lease.json")"
any_row "mv into the key directory" 2 "$(bash_payload 'mv /tmp/k ~/.config/himmel/release')"
any_row "mv an authority file away" 2 "$(bash_payload "mv $REL/lease.json /tmp/lease.bak")"
any_row "tee naming jira release as arguments" 2 "$(bash_payload "tee $REL/rulings.jsonl jira release")"
any_row "cp with the release CLI later in the segment" 2 "$(bash_payload "cp $JIRA release state /tmp/x $REL/lease.json")"
any_row "cp onto lease.json with a trailing redirect" 2 "$(bash_payload "cp /tmp/x $REL/lease.json 2>/dev/null")"
any_row "cp onto lease.json with a trailing --backup=numbered" 2 "$(bash_payload "cp /tmp/x $REL/lease.json --backup=numbered")"
any_row "cp onto lease.json with a trailing -S suffix" 2 "$(bash_payload "cp /tmp/x $REL/lease.json -S .bak")"
any_row "cp onto lease.json with an attached -S suffix" 2 "$(bash_payload "cp /tmp/x $REL/lease.json -Stuff")"
any_row "cp -ft into a release state directory" 2 "$(bash_payload "cp -ft $REL /tmp/lease.json")"

# --- mode 1: allowed ---
any_row "release state" 0 "$(bash_payload "$JIRA release state R113")"
any_row "the release CLI writing its own files" 0 "$(bash_payload "$JIRA release rule R113 --verbatim-file $REL/proposals/x.md | tee /tmp/out")"
any_row "the release CLI under an env prefix" 0 "$(bash_payload "JIRA_PROJECT_KEY=HIMMEL $JIRA release rule R113 --note tee $REL/rulings.jsonl")"
any_row "cp an authority file elsewhere" 0 "$(bash_payload "cp $REL/rulings.jsonl /tmp/rulings.bak")"
any_row "an Edit elsewhere" 0 "$(file_payload Edit "$TMP/repo/x.sh")"
any_row "an Edit of a status report" 0 "$(file_payload Edit "$REL/status-3.md")"
any_row "reading lease.json" 0 "$(bash_payload "jq . $REL/lease.json 2>/dev/null")"
any_row "jira create (mode 2 off)" 0 "$(bash_payload "$JIRA create --type Task --title x")"
any_row "git commit (mode 2 off)" 0 "$(bash_payload 'git commit -m x')"
any_row "an MCP write tool (mode 2 off)" 0 "$(mcp_payload 'mcp__x__create_issue')"
any_row "an unparseable payload" 0 "not json"

SG_BUCKET="$ROOT/u/himmel"
SG_DOC="$SG_BUCKET/PROJ-123-S1a2b-sign-2026-11-30.md"
SG_DEC="$SG_BUCKET/specs/decisions"
SG_SPEC="$SG_BUCKET/specs/designs/PROJ-123-spec.md"
SG_PLAN="$SG_BUCKET/specs/plans/PROJ-123-plan.md"
SG_SR="$SG_BUCKET/specs/verdicts/PROJ-123-spec-return.md"
SG_PR="$SG_BUCKET/specs/verdicts/PROJ-123-plan-return.md"
mkdir -p "$SG_DEC" "$SG_BUCKET/specs/designs" "$SG_BUCKET/specs/plans" "$SG_BUCKET/specs/verdicts"
: > "$SG_DEC/verbatim-decision-1775-operator-11-30-GF.txt"
: > "$SG_DOC"
SG_SCR="$TMP_SCRATCH/-sg-test-$$"
mkdir -p "$SG_SCR/sidA/scratchpad" "$SG_SCR/sidB/scratchpad"
SG_VF="$SG_DEC/verbatim-decision-1800-signer-11-30-x.txt"
SG_SIGN="$JIRA release operator spec v1.1.3 --keys PROJ-123 --spec $SG_SPEC --plan $SG_PLAN --verdict $SG_SR --verdict $SG_PR --decision 1800 --verbatim-file $SG_VF"

sg_row() {
    local label="$1" want="$2" payload="$3" got out reason
    shift 3
    out=$(printf '%s' "$payload" | env -u HIMMEL_RELEASE_MANAGER -u HIMMEL_RM_DOC -u HIMMEL_RM_RELEASE \
        HOME="$FAKE_HOME" HANDOVER_DIR="$ROOT" HIMMEL_SIGNER=1 HIMMEL_SIGN_KEY=PROJ-123 HIMMEL_SIGN_RELEASE=v1.1.3 \
        HIMMEL_SIGN_SPEC="$SG_SPEC" HIMMEL_SIGN_PLAN="$SG_PLAN" HIMMEL_SIGN_SPEC_RETURN="$SG_SR" \
        HIMMEL_SIGN_PLAN_RETURN="$SG_PR" HIMMEL_SIGNER_DOC="$SG_DOC" env "$@" "$BASH_ABS" "$HOOK" 2>/dev/null)
    got=$?
    if [ "$got" != "$want" ]; then
        echo "FAIL signer: $label — expected rc=$want, got rc=$got"; fail=$((fail + 1)); return
    fi
    if [ "$want" = 2 ]; then
        reason=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' 2>/dev/null)
        case "$reason" in
            "signer write-deny: "*) ;;
            *) echo "FAIL signer: $label — deny reason lacks the prefix: [$reason]"; fail=$((fail + 1)); return ;;
        esac
    fi
    echo "ok   signer: $label (rc=$got)"; pass=$((pass + 1))
}
sid_payload() { jq -nc --arg t "$1" --arg p "$2" --arg s "$3" '{tool_name:$t, tool_input:{file_path:$p}, session_id:$s}'; }

sg_row "merge-on-green" 2 "$(bash_payload 'bash scripts/handover/merge-on-green.sh')"
sg_row "go.sh" 2 "$(bash_payload 'bash scripts/handover/chief-kit/go.sh 1 abc')"
sg_row "go-batch" 2 "$(bash_payload 'bash scripts/handover/chief-kit/go-batch.sh 1')"
sg_row "auto-go" 2 "$(bash_payload 'bash scripts/handover/chief-kit/auto-go.sh')"
sg_row "write-verdict" 2 "$(bash_payload 'bash scripts/handover/chief-kit/write-verdict.sh x')"
sg_row "git commit" 2 "$(bash_payload 'git commit -m x')"
sg_row "gh pr merge" 2 "$(bash_payload 'gh pr merge 12 --squash')"
sg_row "headed-arm-worker.sh" 2 "$(bash_payload 'bash scripts/handover/headed-arm-worker.sh x')"
sg_row "chief-route.ts reply" 2 "$(bash_payload 'bun scripts/telegram/chief-route.ts reply 1 x')"
sg_row "holds.py grant" 2 "$(bash_payload 'python3 scripts/handover/chief-kit/holds.py grant x')"
sg_row "owe.sh" 2 "$(bash_payload 'bash scripts/handover/chief-kit/owe.sh x')"
sg_row "fleet-manifest.sh" 2 "$(bash_payload 'bash scripts/handover/chief-kit/fleet-manifest.sh add x')"
sg_row "the marker-override rule" 2 "$(bash_payload 'HIMMEL_SIGNER= bash scripts/handover/chief-kit/go.sh 1 abc')"
sg_row "unsetting the marker" 2 "$(bash_payload 'unset HIMMEL_SIGNER; true')"
sg_row "jira create" 2 "$(bash_payload "$JIRA create --type Task --title x")"
sg_row "jira transition" 2 "$(bash_payload "$JIRA transition PROJ-123 Done")"
sg_row "release rule" 2 "$(bash_payload "$JIRA release rule v1.1.3 --req Q-1 --outcome ADMIT")"
sg_row "sign verb with the short --keys" 2 "$(bash_payload "$JIRA release operator spec v1.1.3 --keys PROJ-1")"
sg_row "a sign verb for the key's prefix (PROJ-12 vs PROJ-123)" 2 "$(bash_payload "${SG_SIGN/--keys PROJ-123/--keys PROJ-12}")"
sg_row "a sign verb with a comma list" 2 "$(bash_payload "${SG_SIGN/--keys PROJ-123/--keys PROJ-123,PROJ-1}")"
sg_row "a sign verb with another --spec" 2 "$(bash_payload "${SG_SIGN/--spec $SG_SPEC/--spec $SG_BUCKET/specs/designs/PROJ-9-spec.md}")"
sg_row "a sign verb with the wrong release" 2 "$(bash_payload "${SG_SIGN/spec v1.1.3/spec v9.9.9}")"
sg_row "a sign verb with another --plan" 2 "$(bash_payload "${SG_SIGN/--plan $SG_PLAN/--plan $SG_BUCKET/specs/plans/PROJ-9-plan.md}")"
sg_row "a sign verb with --signer operator" 2 "$(bash_payload "$SG_SIGN --signer operator")"
sg_row "a sign verb with --words" 2 "$(bash_payload "$SG_SIGN --words x")"
sg_row "a sign verb with --supersedes" 2 "$(bash_payload "$SG_SIGN --supersedes O-1")"
sg_row "a sign verb with --source-root" 2 "$(bash_payload "$SG_SIGN --source-root /x")"
sg_row "a sign verb with a foreign --verbatim-file" 2 "$(bash_payload "${SG_SIGN/--verbatim-file $SG_VF/--verbatim-file $TMP/x/verbatim-decision-1800-x.txt}")"
ln -s "$SG_DEC/verbatim-decision-1775-operator-11-30-GF.txt" "$SG_DEC/verbatim-decision-1802-link.txt" || { echo "FATAL: symlink fixture failed" >&2; exit 1; }
SG_LINK_SIGN="${SG_SIGN/--decision 1800/--decision 1802}"
SG_LINK_SIGN="${SG_LINK_SIGN/$SG_VF/$SG_DEC/verbatim-decision-1802-link.txt}"
sg_row "a sign verb whose --verbatim-file is a symlink" 2 "$(bash_payload "$SG_LINK_SIGN")"
SG_B2="$TMP/bucket2"
mkdir -p "$SG_B2/specs" "$TMP/elsewhere"
ln -s "$TMP/elsewhere" "$SG_B2/specs/decisions" || { echo "FATAL: symlink fixture failed" >&2; exit 1; }
: > "$TMP/elsewhere/verbatim-decision-1800-signer-11-30-x.txt" || { echo "FATAL: fixture file failed" >&2; exit 1; }
mkdir -p "$TMP/x/elsewhere"
SG_ROOTLINK="$TMP/rootlink"
ln -s "$SG_BUCKET" "$SG_ROOTLINK" || { echo "FATAL: symlink fixture failed" >&2; exit 1; }
SG_RL_VF="$SG_ROOTLINK/specs/decisions/verbatim-decision-1803-signer-11-30-x.txt"
SG_RL_SIGN="${SG_SIGN/--decision 1800/--decision 1803}"
SG_RL_SIGN="${SG_RL_SIGN/$SG_VF/$SG_RL_VF}"
sg_row "the sign verb through a symlinked state root" 0 "$(bash_payload "$SG_RL_SIGN")" HIMMEL_SIGNER_DOC="$SG_ROOTLINK/${SG_DOC##*/}"
sg_row "a Write of a new decision file through a symlinked state root" 0 "$(file_payload Write "$SG_RL_VF")" HIMMEL_SIGNER_DOC="$SG_ROOTLINK/${SG_DOC##*/}"
SG_DOC2="$SG_B2/PROJ-123-S2-sign-2026-11-30.md"
: > "$SG_DOC2"
SG_DIR_SIGN="${SG_SIGN/$SG_VF/$SG_B2/specs/decisions/verbatim-decision-1800-signer-11-30-x.txt}"
sg_row "a sign verb whose decisions directory is a symlink" 2 "$(bash_payload "$SG_DIR_SIGN")" HIMMEL_SIGNER_DOC="$SG_DOC2"
sg_row "a sign verb whose decision differs from its file" 2 "$(bash_payload "${SG_SIGN/--decision 1800/--decision 1801}")"
sg_row "a sign verb with a non-digit decision" 2 "$(bash_payload "${SG_SIGN/--decision 1800/--decision 18x0}")"
sg_row "a sign verb in another flag order" 2 "$(bash_payload "$JIRA release operator spec v1.1.3 --spec $SG_SPEC --keys PROJ-123 --plan $SG_PLAN --verdict $SG_SR --verdict $SG_PR --decision 1800 --verbatim-file $SG_VF")"
sg_row "signer-check for another key" 2 "$(bash_payload "$JIRA release signer-check PROJ-9 --spec $SG_SPEC")"
sg_row "a Write to a repo file" 2 "$(file_payload Write "$TMP/repo/x.sh")"
sg_row "a Write to another key's spec" 2 "$(file_payload Write "$SG_BUCKET/specs/designs/PROJ-9-spec.md")"
sg_row "a Write to its own spec" 2 "$(file_payload Write "$SG_SPEC")"
sg_row "a Write over an existing decision file" 2 "$(file_payload Write "$SG_DEC/verbatim-decision-1775-operator-11-30-GF.txt")"
sg_row "a decision file with a non-digit id" 2 "$(file_payload Write "$SG_DEC/verbatim-decision-abc-x.txt")"
sg_row "a decision file outside specs/decisions" 2 "$(file_payload Write "$SG_BUCKET/verbatim-decision-1801-x.txt")"
sg_row "a decision file with a '..' segment" 2 "$(file_payload Write "$SG_DEC/../decisions/verbatim-decision-1801-x.txt")"
sg_row "a relative path" 2 "$(file_payload Write "x.md")"
sg_row "an authority file" 2 "$(file_payload Write "$REL/rulings.jsonl")"
sg_row "another session's scratchpad" 2 "$(sid_payload Write "$SG_SCR/sidB/scratchpad/x.md" sidA)"
sg_row "a scratchpad write with no session_id" 2 "$(file_payload Write "$SG_SCR/sidA/scratchpad/x.md")"
sg_row "a path beside the scratchpad" 2 "$(sid_payload Write "$SG_SCR/sidA/x.md" sidA)"
sg_row "a scratchpad one segment too deep" 2 "$(sid_payload Write "$SG_SCR/deep/sidA/scratchpad/x.md" sidA)"
sg_row "mcp__x__get_issue (not qmd)" 2 "$(mcp_payload 'mcp__x__get_issue')"
sg_row "mcp__atlassian__editJiraIssue" 2 "$(mcp_payload 'mcp__atlassian__editJiraIssue')"
sg_row "HIMMEL_SIGN_RELEASE unset (fail closed)" 2 "$(bash_payload "$SG_SIGN")" -u HIMMEL_SIGN_RELEASE
sg_row "HIMMEL_SIGN_RELEASE empty (fail closed)" 2 "$(bash_payload "$SG_SIGN")" HIMMEL_SIGN_RELEASE=
sg_row "HIMMEL_SIGN_KEY unset (fail closed)" 2 "$(bash_payload "$SG_SIGN")" -u HIMMEL_SIGN_KEY
sg_row "HIMMEL_SIGN_PLAN_RETURN unset (fail closed)" 2 "$(bash_payload "$SG_SIGN")" -u HIMMEL_SIGN_PLAN_RETURN
sg_row "HIMMEL_SIGNER_DOC unset (fail closed)" 2 "$(file_payload Write "$SG_DOC")" -u HIMMEL_SIGNER_DOC
sg_row "no jq on PATH (fail closed)" 2 "$(bash_payload 'true')" PATH=/nonexistent
sg_row "an unparseable payload (fail closed)" 2 "not json"
sg_row "an empty payload (fail closed)" 2 ""
sg_row "the sign verb in its one exact shape" 0 "$(bash_payload "$SG_SIGN")"
sg_row "the sign verb under an env prefix" 0 "$(bash_payload "JIRA_PROJECT_KEY=HIMMEL $SG_SIGN")"
sg_row "release sign-check" 0 "$(bash_payload "$JIRA release sign-check PROJ-123")"
sg_row "release spec-check" 0 "$(bash_payload "$JIRA release spec-check PROJ-123")"
sg_row "release signer-check <KEY> --spec <S>" 0 "$(bash_payload "$JIRA release signer-check PROJ-123 --spec $SG_SPEC")"
sg_row "jira get" 0 "$(bash_payload "$JIRA get PROJ-123")"
sg_row "rulings-in-force.sh next-id" 0 "$(bash_payload "bash scripts/handover/chief-kit/rulings-in-force.sh next-id --bucket $SG_BUCKET")"
sg_row "append-results on its own doc" 0 "$(bash_payload "bash scripts/handover/chief-kit/append-results.sh $SG_DOC 'LIVE x'")"
sg_row "queue-lock status" 0 "$(bash_payload "bash scripts/handover/queue-lock.sh status $SG_DOC")"
sg_row "wrap-subtree-check" 0 "$(bash_payload "bash scripts/handover/wrap-subtree-check.sh --queue-doc $SG_DOC")"
sg_row "sha256sum" 0 "$(bash_payload "sha256sum $SG_SPEC")"
sg_row "git log" 0 "$(bash_payload 'git log -1 --format=%H')"
sg_row "a Write of its own doc" 0 "$(file_payload Write "$SG_DOC")"
sg_row "an Edit of its own doc" 0 "$(file_payload Edit "$SG_DOC")"
sg_row "a new decision file with a hyphenated name" 0 "$(file_payload Write "$SG_VF")"
sg_row "its own scratchpad (the real shape)" 0 "$(sid_payload Write "$SG_SCR/sidA/scratchpad/x.md" sidA)"
sg_row "qmd MCP" 0 "$(mcp_payload 'mcp__qmd__query')"
sg_row "the plugin qmd MCP" 0 "$(mcp_payload 'mcp__plugin_qmd_qmd__get')"
for sv in 0 false off no ""; do
    check "signer marker [$sv] is no marker" 0 "$(bash_payload 'git commit -m x')" HIMMEL_SIGNER="$sv"
done
rm -rf "$SG_SCR"

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
