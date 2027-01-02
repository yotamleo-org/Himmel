#!/usr/bin/env bash
# evidence: the Claude Cloud kit, its pages, its command, its ticket sorter and the programs that followed its sessions are gone; the dispatcher refuses the sorter's flag and lists a ticket after one live look at its status; the dispatcher offers a ticket that an old cloud session row names, still in the order of the chief's priority line, the owner sampler runs without that file, the fleet page lists the local sessions and no cloud session, asks GitHub nothing and offers no cloud filter, and no live list names a removed or missing file
# verify: fix
# mutate: scripts/handover/chief-kit/next-dispatchable.sh::live_rows = live_on and os.environ.get('ND_LIVE') == '1'
# mutate-with: live_rows = False
# tools: bun
# not-shown: the fleet page drawn in a browser, the built docs site, whose menu and page list are read as files, and a whole tick over a live fleet
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

missing() {
    local what="$1" f n=0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        n=$((n + 1))
        [ -e "$f" ] || { echo "$what: the file ${f##*/} is missing"; fail "$what names a missing file"; }
    done
    [ "$n" -gt 0 ] || fail "$what could not be read"
}

hits="$(grep -rlE '/cloud-route|cloud-environment|cloud-brief-template|scripts/cloud/' docs/README.md docs/commands-catalog.md docs/tooling-catalog.md site/astro.config.mjs marketplace/plugins/himmel-ops scripts/models)"
case $? in
    0) echo "named in: $(printf '%s\n' "$hits" | sed 's#.*/##' | sort | paste -sd' ' -) ;"; fail "a menu, catalog or prompt list still names the cloud lane" ;;
    1) ;;
    *) fail "a menu or catalog cannot be read" ;;
esac
echo "site menu, catalogs and prompt lists: no cloud lane entry"

for p in scripts/cloud docs/setup/cloud-environment.md docs/handover/cloud-brief-template.md marketplace/plugins/himmel-ops/commands/cloud-route.md \
    scripts/lanes/cloud-route.mjs scripts/lanes/cloud-capabilities.json scripts/lanes/tests/cloud-route.test.mjs; do
    [ ! -e "$p" ] || { echo "the file ${p##*/} is still present"; fail "a cloud lane file is still there"; }
done
hits="$(grep -rlE 'cloud-route|cloud-capabilities|CLOUD-OK|DISPATCH_CLASSIFY' scripts/lanes scripts/lib scripts/cr scripts/ci scripts/qa scripts/models scripts/new-file-lists.mjs scripts/handover/librarian.sh scripts/handover/chief-kit/next-dispatchable.sh scripts/handover/chief-kit/not-ready.sh docs/handover docs/internals)"
case $? in
    0) echo "named in: $(printf '%s\n' "$hits" | sed 's#.*/##' | sort | paste -sd' ' -) ;"; fail "a live file still names the ticket sorter" ;;
    1) ;;
    *) fail "the lanes and the chief's tools cannot be read" ;;
esac
echo "cloud lane files: gone"

for p in cloud-liveness.mjs launch-cloud.sh test-launch-cloud.sh shepherd.sh test-shepherd.sh; do
    [ ! -e "scripts/handover/chief-kit/$p" ] || { echo "the file ${p##*/} is still present"; fail "a program that followed cloud sessions is still there"; }
done
hits="$(grep -rlE 'launch-cloud|cloud-liveness|cloud-sessions|cloud-takeover|chief-kit/shepherd' .claude/settings.json scripts/lanes/plugin-profiles.json scripts/ci/ci-trust-paths.txt docs/handover scripts/handover scripts/state)"
case $? in
    0) echo "named in: $(printf '%s\n' "$hits" | sed 's#.*/##' | sort | paste -sd' ' -) ;"; fail "a live file still names the session tracking" ;;
    1) ;;
    *) fail "the chief's tools cannot be read" ;;
esac
echo "session tracking: gone from the chief's tools"

jq -r '.pins[].file' scripts/upstreams/literal-pins.json | missing "the upstream literal pins" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/ci/suite-tiers.tsv | missing "the suite tiers" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/ci/suite-durations.tsv | missing "the suite durations" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/qa/feature-map.tsv | missing "the feature map" || exit 1
awk '!/^#/ && NF { print "docs/" $1 }' site/allowlist.txt | missing "the site page list" || exit 1
echo "lists: every named file exists"

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
KP=HIMMEL
D="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$D"' EXIT
export HIMMEL_SECRETS_KEYRING=off
export HOME="$D/home" HANDOVER_DIR="$D/ho" USER_SLUG=tester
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

kit='scripts/handover/chief-kit'
JIRA_DONE="$KP-9101" NEXT_DISPATCH_JIRA_CMD="$PWD/$kit/fixtures/jira-from-mirror.sh" \
    bash "$kit/next-dispatchable.sh" --top 5 --why --doc "$D/bucket/chief.md" --owners "$KP-9103" > "$D/rows" 2> "$D/err" || { cat "$D/err"; fail "the dispatcher did not run with live reads"; }
cut -f1,2 "$D/rows" | grep "$KP-910[12]" | grep -E '^(LOCAL|# drop)' | sed 's/^/live look: /'
[ "$(grep -c "^LOCAL	$KP-9102	" "$D/rows")" = 1 ] || fail "a ticket that is still To Do is not listed after the live look"
grep -q "^# drop $KP-9101 live status Done" "$D/rows" || fail "a ticket that is Done is not dropped after the live look"
bash "$kit/next-dispatchable.sh" --classify > "$D/refused" 2>&1
[ "$?" = 2 ] || { head -3 "$D/refused"; fail "the dispatcher still takes the sorter's flag"; }
echo "dispatcher: knows no sorter"

bash scripts/handover/chief-kit/ticket-hold.sh "$KP-9101" --release --cloud-session session_old --reason r --owner chief > "$D/hold" 2>&1
[ "$?" = 2 ] || { cat "$D/hold"; fail "the hold tool still takes a cloud session over"; }
echo "hold tool: knows no cloud session"

cat > "$D/page.ts" <<'TS'
import { chmodSync, existsSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const load = (p: string) => import(pathToFileURL(resolve(p)).href);
const { startServer } = await load("scripts/config-ui/server.ts");
const { fleetFixture, FLEET } = await load("scripts/config-ui/tests/agui-fleet-fixture.ts");
const fx = fleetFixture(process.argv[2]);
const bucket = join(fx.env.HANDOVER_DIR, "yotam", "himmel");
const ticket = "ACME-901", brief = join(bucket, `cloud-brief-${ticket}.md`), calls = join(fx.dir, "gh-calls"), gh = join(fx.dir, "gh");
writeFileSync(brief, `cloud-pilot: ${ticket} (console ${FLEET.console.name})\n`);
writeFileSync(join(bucket, "cloud-route.jsonl"), JSON.stringify({ ticket, class: "CLOUD-OK", reason: "x", brief, time: new Date().toISOString() }) + "\n");
writeFileSync(gh, `#!/bin/sh\necho called >> '${calls}'\necho '{"data":{"t0":{"nodes":[]}}}'\n`);
chmodSync(gh, 0o755);
const token = "e".repeat(64);
const s = startServer({
  onIdle: () => {}, port: 0, token,
  env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", ...fx.env, CONFIG_UI_GH: gh },
});
const body = await (await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": token } })).json();
for (const r of body.sessions) console.log(`${r.role} ${r.name} under ${r.parent ?? "nobody"}`);
console.log(`github asked: ${existsSync(calls) ? "yes" : "no"}`);
s.stop();
process.exit(0);
TS
bun "$D/page.ts" "$D/fleet" > "$D/page" 2> "$D/page.err" || { tail -5 "$D/page.err"; fail "the fleet page did not answer"; }
sed -E 's/(-[^ -]+)-[^ ]*/\1/g; s/^/fleet page: /' "$D/page"
! grep -q '^cloud ' "$D/page" || fail "the fleet page still shows a cloud session"
[ "$(tail -1 "$D/page")" = "github asked: no" ] || fail "the fleet page still asks GitHub about cloud sessions"
[ "$(grep -c '^worker ACME-90' "$D/page")" = 2 ] || fail "the fleet page no longer lists the local workers"
grep -qE '^worker ACME-901-.* under HIMMEL-nextleg-.*-chief$' "$D/page" || fail "a worker on an old cloud ticket no longer hangs under its chief"
web='scripts/config-ui/agui-web'
grep -qx 'const LANES = \["native", "t3"\];' "$web/src/FleetMenu.tsx" || fail "the fleet page still offers a cloud filter"
echo "fleet page: local sessions only"
echo "EVIDENCE-CLAIM holds"
exit 0
