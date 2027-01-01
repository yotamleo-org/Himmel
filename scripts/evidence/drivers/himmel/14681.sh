#!/usr/bin/env bash
# evidence: the Claude Cloud kit, its pages, its command and the programs that followed its sessions are gone; the dispatcher offers a ticket that an old cloud session row names, still in the order of the chief's priority line, the owner sampler runs without that file, and no live list names a removed or missing file
# verify: fix
# mutate: scripts/handover/chief-kit/next-dispatchable.sh::prio_order = read_priority_line(os.environ.get('ND_DOC', ''))
# mutate-with: prio_order = {}
# not-shown: the built docs site, whose menu and page list are read as files, and a whole tick over a live fleet
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

missing() {
    local what="$1" f n=0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        n=$((n + 1))
        [ -e "$f" ] || { echo "$what names a missing file: $f"; fail "$what names a missing file"; }
    done
    [ "$n" -gt 0 ] || fail "$what could not be read"
}

jq -r '.pins[].file' scripts/upstreams/literal-pins.json | missing "the upstream literal pins" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/ci/suite-tiers.tsv | missing "the suite tiers" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/ci/suite-durations.tsv | missing "the suite durations" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/qa/feature-map.tsv | missing "the feature map" || exit 1
jq -r '.. | strings' scripts/models/prompt-targets.json | grep -E '^(docs|scripts|marketplace|\.claude)/' | grep -v '[*]' | missing "the prompt targets" || exit 1
awk '!/^#/ && NF { print "docs/" $1 }' site/allowlist.txt | missing "the site page list" || exit 1
echo "lists: every named file exists"

hits="$(grep -rlE '/cloud-route|cloud-environment|cloud-brief-template|scripts/cloud/' docs/README.md docs/commands-catalog.md docs/tooling-catalog.md site/astro.config.mjs marketplace/plugins/himmel-ops)"
case $? in
    0) printf '%s\n' "$hits" | sort; fail "a menu or catalog still names the cloud lane" ;;
    1) ;;
    *) fail "a menu or catalog cannot be read" ;;
esac
echo "site menu and catalogs: no cloud lane entry"

grep -nE 'scripts/cloud/|cloud-brief|claude --cloud' scripts/lanes/cloud-route.mjs
case $? in
    0) fail "the router still writes a brief that names the removed set-up" ;;
    1) ;;
    *) fail "the router cannot be read" ;;
esac
said="$(CLOUD_ROUTE_JIRA_CMD=false CLOUD_ROUTE_GH_CMD=false node scripts/lanes/cloud-route.mjs --bucket no-such-folder --chief c ACME-1 2>&1)"
case "$?:$said" in
    2:usage:*) ;;
    *) printf '%s\n' "$said"; fail "the router takes a call that is not --classify-only" ;;
esac
echo "router: writes no cloud brief, and only sorts tickets"

for p in scripts/cloud docs/setup/cloud-environment.md docs/handover/cloud-brief-template.md marketplace/plugins/himmel-ops/commands/cloud-route.md; do
    [ ! -e "$p" ] || { echo "still present: $p"; fail "a cloud lane file is still there"; }
done
echo "cloud lane files: gone"

for p in cloud-liveness.mjs launch-cloud.sh test-launch-cloud.sh shepherd.sh test-shepherd.sh; do
    [ ! -e "scripts/handover/chief-kit/$p" ] || { echo "still present: $p"; fail "a program that followed cloud sessions is still there"; }
done
hits="$(grep -rlE 'launch-cloud|cloud-liveness|cloud-sessions|cloud-takeover|chief-kit/shepherd' .claude/settings.json scripts/lanes/plugin-profiles.json scripts/ci/ci-trust-paths.txt docs/handover scripts/handover scripts/state)"
case $? in
    0) printf '%s\n' "$hits" | sort; fail "a live file still names the session tracking" ;;
    1) ;;
    *) fail "the chief's tools cannot be read" ;;
esac
echo "session tracking: gone from the chief's tools"

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
KP=HIMMEL
D="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$D"' EXIT
export HOME="$D/home" HIMMEL_SECRETS_KEYRING=off HANDOVER_DIR="$D/ho" USER_SLUG=tester
export NEXT_DISPATCH_GIT_DIR="$D/main" NEXT_DISPATCH_MIRROR="$D/mirror/HIMMEL" TICKET_STATUS_STATE_DIR="$D/state"
export HIMMEL_ADMISSIONS_LEDGER="$D/none.jsonl" NEXT_DISPATCH_GH_CMD="$D/gh" NEXT_DISPATCH_JIRA_CLI="$D/core.js"
mkdir -p "$HOME" "$HANDOVER_DIR" "$NEXT_DISPATCH_MIRROR" "$TICKET_STATUS_STATE_DIR" "$D/bucket" "$D/config/sessions" || fail "no fixture folders"
printf 'v1.0.1\tfalse\t\n' > "$D/mirror/HIMMEL.versions.tsv"
git init -q -b main "$D/main" || fail "no fixture repository"
git -C "$D/main" -c user.name=ev -c user.email=ev -c commit.gpgsign=false commit -q --allow-empty -m init || fail "no fixture commit"
git -C "$D/main" update-ref refs/remotes/origin/main HEAD || fail "no fixture origin/main"
printf '#!/usr/bin/env bash\nexit 0\n' > "$D/gh"
chmod +x "$D/gh" || fail "no gh stand-in"
cat > "$D/core.js" <<'JS'
const a = process.argv.slice(2);
for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
JS
ticket() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\npriority: "%s"\nparent: null\nlabels: []\nfixVersions: ["v1.0.1"]\nlinks: []\n---\n\n# %s: fixture\n\n## Description\n\nEdit %s only.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n\n## Comments\n' \
        "$1" "$2" "$2" "$3" "$1" "$4" > "$NEXT_DISPATCH_MIRROR/$1.md"
}
ticket "$KP-9101" "To Do" Low scripts/lib/ev-one.sh
ticket "$KP-9102" "To Do" Medium scripts/lib/ev-two.sh
ticket "$KP-9103" "In Progress" Low scripts/lib/ev-three.sh
printf '# chief\n\n## Live state\n\npriority: 9101\n' > "$D/bucket/chief.md"
printf '{"schema":1,"workers":[]}\n' > "$D/bucket/c.fleet.json"

sampled="$(bash scripts/handover/chief-kit/trust-owner-sample.sh --mirror "$NEXT_DISPATCH_MIRROR" --bucket "$D/bucket" --config-dir "$D/config" 2>&1)"
rc=$?
echo "owner sampler: $sampled"
[ "$rc" = 0 ] || fail "the owner sampler asks for a list of cloud sessions"
[ "$(printf '%s\n' "$sampled" | jq -r .owner_kind)" = UNOWNED ] || fail "the owner sampler gives the wrong owner"

printf '2026-10-10T15:56:20Z\t%s\tsession_old\tclaude --teleport session_old\n' "$KP-9101" > "$D/bucket/cloud-sessions.tsv"
bash scripts/handover/chief-kit/next-dispatchable.sh --no-classify --top 5 --why --doc "$D/bucket/chief.md" --owners "$KP-9103" > "$D/rows" 2> "$D/err" || { cat "$D/err"; fail "the dispatcher did not run"; }
order="$(grep '^LOCAL' "$D/rows" | cut -f2 | paste -sd' ' -)"
echo "dispatcher offers: $order"
case " $order " in *" $KP-9101 "*) ;; *) grep "$KP-9101" "$D/rows"; fail "an old cloud session row still holds a ticket back" ;; esac
[ "$order" = "$KP-9101 $KP-9102" ] || fail "the priority line no longer decides the order"

bash scripts/handover/chief-kit/ticket-hold.sh "$KP-9101" --release --cloud-session session_old --reason r --owner chief > "$D/hold" 2>&1
[ "$?" = 2 ] || { cat "$D/hold"; fail "the hold tool still takes a cloud session over"; }
echo "hold tool: knows no cloud session"
echo "EVIDENCE-CLAIM holds"
exit 0
