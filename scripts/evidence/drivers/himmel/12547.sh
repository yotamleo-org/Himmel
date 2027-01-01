#!/usr/bin/env bash
# evidence: a ticket that only another ticket's merge names as done is listed apart, to be checked, not as merged but not closed; an open owed row takes it out of both lists.
# verify: fix
# mutate: scripts/handover/chief-kit/next-dispatchable.sh::or k in closed
# not-shown: the count on the live ticket mirror, and a GitHub or Jira answer; both are stand-ins here (https://github.com/yotamleo-org/Himmel)
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
kit="$PWD/scripts/handover/chief-kit"
[ -f "$kit/next-dispatchable.sh" ] || fail "the dispatcher is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-12547.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HANDOVER_DIR="$w/ho" USER_SLUG=tester
export TICKET_STATUS_STATE_DIR="$w/ts-none" HIMMEL_ADMISSIONS_LEDGER="$w/ledger-none.jsonl"
nd() { export "NEXT_DISPATCH_$1=$2"; }
nd BODY_CACHE off
nd NOW 1796000000
export HIMMEL_CORE_CHECK_BATCH=off
P=ACME
mirror="$w/jira-mirror/$P"
mkdir -p "$HOME" "$HANDOVER_DIR" "$w/b" "$mirror" "$w/git" || fail "no fixture"

cat > "$w/jira.js" <<'JS'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else process.exit(2);
JS
cat > "$w/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in "pr list") exit 0 ;; "pr view") exit 1 ;; esac
exit 64
SH
cat > "$w/classify" <<'SH'
#!/usr/bin/env bash
for k in "$@"; do printf '%s\tLOCAL-NATIVE\tstub\n' "$k"; done
SH
chmod +x "$w/gh" "$w/classify"
printf '{"schema":1,"workers":[]}\n' > "$w/b/fleet.json"
printf 'v1.0.1\tfalse\t\n' > "$mirror.versions.tsv"

gc() { git -C "$w/git" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git -C "$w/git" init -q -b main || fail "no fixture repository"
gc commit -q --allow-empty -m init || fail "no fixture main"
commit() { printf '%s\n' "$1" > "$w/msg"; gc commit -q --allow-empty -F "$w/msg" || fail "no fixture commit"; }
for n in 30 70 72 73 75; do
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: cited on main\n\n## Description\n\nEdit scripts/lib/s%s.sh.\n\nDoD\n- the row is green\n\nProof\n- a row that fails before the change\n' \
        "$P-$n" "$P-$n" "$n" > "$mirror/$P-$n.md"
done
other() {
    commit "feat(x): [$P-999] $1 (#$2)

## Ticket coverage

- $3: done

${4:-completes-ticket: yes}"
}
commit "fix(x): [$P-30] shipped whole (#100)"
other slice 110 "one small part of $P-70"
other handoff 112 "the follow-up now sits with $P-72"
commit "fix(x): [$P-73] shipped, a step still owed (#113)"
other closes 116 "the fix for $P-75" "Closes $P-75"
bash "$kit/owe.sh" add --bucket "$w/b" --chief fx --kind step --key "$P-73" --text "run it on the other host" > /dev/null || fail "no owed row"

nd GIT_DIR "$w/git"
nd MAIN_REF main
nd JIRA_CLI "$w/jira.js"
nd MIRROR "$mirror"
nd GH_CMD "$w/gh"
nd CLASSIFY_CMD "$w/classify"
out="$(bash "$kit/next-dispatchable.sh" --workers-from "$w/b/fleet.json" --owners "$P-999" --top 30 2>/dev/null)" || fail "the dispatcher ended with exit $?"
listed="$(awk -F'\t' '$1 == "# close-track" && $2 == "MERGED-NOT-CLOSED" { print $3 }' <<<"$out" | sort | tr '\n' ' ')"
cited="$(awk -F'\t' '$1 == "# close-track" && $2 == "CITED-DONE" { print $3 }' <<<"$out" | sort | tr '\n' ' ')"
echo "1. merged but not closed: ${listed:-none}"
echo "   expected: $P-30 (subject) and $P-75 (Closes line)"
[ "$listed" = "$P-30 $P-75 " ] || fail "the listed tickets are not the two expected"
echo "2. named as done elsewhere, check before closing: ${cited:-none}"
echo "   expected: $P-70 (another slice) and $P-72 (hand-off); $P-73 (open owed row) in neither"
[ "$cited" = "$P-70 $P-72 " ] || fail "the cited-only tickets are not listed apart"
echo "EVIDENCE-CLAIM holds"
