#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"
. "$REPO_REAL/scripts/lib/himmel-tmp.sh"
tmp="$(himmel_tmp_mkdir chief-short)" || { echo "test-chief-short: himmel_tmp_mkdir failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
mkdir -p "$HOME"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_BUS_NAME CHIEF_CONTEXT
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
export HANDOVER_REGISTRY="$tmp/no-registry.json"
export BRIDGE_ROOT="$tmp/bridge"
export HIMMEL_CONFIG_DIR="$tmp/config"
export HIMMEL_RELEASE_STATE_DIR="$tmp/releases"
export UNGUARDED_LAUNCH_OK=1

fails=0
check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: [$2]!=[$3]"
        fails=$((fails + 1))
    fi
}

fixture_repo="$tmp/repo"
mkdir -p "$fixture_repo/scripts" "$fixture_repo/docs" "$tmp/releases"
git init -q "$fixture_repo"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$fixture_repo/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$fixture_repo/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$fixture_repo/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$fixture_repo/docs/${_e##*/}" ;;
    esac
done
rm -rf "$fixture_repo/scripts/handover/chief-kit" "$fixture_repo/scripts/cr"

C="$fixture_repo/scripts/handover/chief/chief.sh"
QL="$fixture_repo/scripts/handover/queue-lock.sh"
root="$tmp/handovers"
mkdir -p "$root"
today="$(date +%F)"

chief() {
    ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/work" bash "$C" "$@" )
}

token_of() {
    printf '%s\n' "$1" | sed -n 's/^release-token: //p' | tr -d '\140'
}

out_new="$(chief new --bucket demo 2>&1)"
rc_new=$?
check "1 new succeeds without chief-kit" "$rc_new" "0"
docA="$(printf '%s\n' "$out_new" | sed -n 's/^doc: //p')"
tokA="$(token_of "$out_new")"
check "1 new writes handover page" "$([ -f "$docA" ] && echo yes)" "yes"
check "1 new prints release-token" "$([ -n "$tokA" ] && echo yes)" "yes"
check "1 new prints launch line" "$(printf '%s\n' "$out_new" | grep -c '^launch: ')" "1"
check "1 template has no unresolved placeholders" "$(grep -c '{{' "$docA")" "0"
check "1 template names no chief-kit ceremony" "$(grep -cE 'chief-kit/|action-zero\.sh|chief-wait\.sh|append-results\.sh|worker-token\.sh|owe\.sh|merge-go\.md' "$docA")" "0"

rc_dup=0
out_dup="$(chief start "$docA" 2>&1)" || rc_dup=$?
check "2 second start on the same held page is refused" "$([ "$rc_dup" -ne 0 ] && echo refused || echo allowed)" "refused"
check "2 refused second start names the held queue lock" "$(printf '%s\n' "$out_dup" | grep -c 'queue lock is already held')" "1"
check "2 refused second start prints no launch line" "$(printf '%s\n' "$out_dup" | grep -c '^launch: ')" "0"

rc_dup_flag=0
out_dup_flag="$(chief start --doc "$docA" 2>&1)" || rc_dup_flag=$?
check "2b second start via --doc on the same held page is also refused" "$([ "$rc_dup_flag" -ne 0 ] && echo refused || echo allowed)" "refused"
check "2b refused --doc start names the held queue lock" "$(printf '%s\n' "$out_dup_flag" | grep -c 'queue lock is already held')" "1"
check "2b refused --doc start prints no launch line" "$(printf '%s\n' "$out_dup_flag" | grep -c '^launch: ')" "0"

HANDOVER_DIR="$root" bash "$QL" release "$docA" "$tokA" >/dev/null 2>&1

rm -rf "$tmp/dry-work"
rc_dry=0
out_dry="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/dry-work" bash "$C" start "$docA" --dry-run ) 2>&1 )" || rc_dry=$?
check "3 start --dry-run succeeds" "$rc_dry" "0"
check "3 start --dry-run prints would-launch" "$(printf '%s\n' "$out_dry" | grep -c '^would-launch: ')" "1"
check "3 start --dry-run does not create work dir" "$([ ! -e "$tmp/dry-work" ] && echo clean || echo created)" "clean"
rc_st_dry=0
HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1 || rc_st_dry=$?
check "3 start --dry-run leaves lock free" "$rc_st_dry" "0"

chmod 600 "$docA"
rc_start=0
out_start="$(chief start "$docA" 2>&1)" || rc_start=$?
check "4 start succeeds once lock is free" "$rc_start" "0"
tokStart="$(token_of "$out_start")"
check "4 start acquires queue lock and prints release-token" "$([ -n "$tokStart" ] && echo yes)" "yes"
check "4 start updates release-token inside the handover page" "$(grep -cF "$tokStart" "$docA")" "1"
check "4 start replaces old release-token inside the handover page" "$(grep -cF "$tokA" "$docA")" "0"
mode_docA="$(stat -c %a "$docA" 2>/dev/null || stat -f %Lp "$docA" 2>/dev/null)"
check "4 start preserves 0600 permissions on handover page" "$mode_docA" "600"
check "4 start prints handover-dir" "$(printf '%s\n' "$out_start" | grep -cFx "handover-dir: $(dirname "$docA")")" "1"
check "4 start prints launch line naming the page" "$(printf '%s\n' "$out_start" | grep -c "^launch: .*load $docA and continue")" "1"
rc_st_held=0
HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1 || rc_st_held=$?
check "4 lock is held after start" "$rc_st_held" "11"

rc_dup2=0
out_dup2="$(chief start "$docA" 2>&1)" || rc_dup2=$?
check "4b another start on the same page is refused while held" "$([ "$rc_dup2" -ne 0 ] && echo refused || echo allowed)" "refused"
check "4b second start refusal names the held queue lock" "$(printf '%s\n' "$out_dup2" | grep -c 'queue lock is already held')" "1"
rc_rec_held=0
out_rec_held="$(chief recover "$docA" 2>&1)" || rc_rec_held=$?
check "4c recover refuses while predecessor queue lock is still held" "$([ "$rc_rec_held" -ne 0 ] && echo refused || echo allowed)" "refused"
check "4c recover refusal names the held predecessor lock" "$(printf '%s\n' "$out_rec_held" | grep -c 'queue lock is still held')" "1"
lock_owner_file=""
for _of in "$root/.locks/queue"/*.lock/owner.json; do
    [ -f "$_of" ] && { lock_owner_file="$_of"; break; }
done
cp "$lock_owner_file" "$tmp/owner-backup.json"
jq '.host = "remote-host.invalid"' "$tmp/owner-backup.json" > "$lock_owner_file"
rc_rec_stale=0
out_rec_stale="$(QUEUE_LOCK_TTL_SECONDS=0 chief recover "$docA" 2>&1)" || rc_rec_stale=$?
cp "$tmp/owner-backup.json" "$lock_owner_file"
check "4c recover refuses STALE lock that is not STALE-DEAD" "$([ "$rc_rec_stale" -ne 0 ] && echo refused || echo allowed)" "refused"
check "4c STALE refusal names not provably dead" "$(printf '%s\n' "$out_rec_stale" | grep -c 'not provably dead')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docA" "$tokStart" >/dev/null 2>&1

bus_stub="$tmp/bus-stub"
prof_stub="$tmp/profiles-stub.mjs"
cat > "$prof_stub" <<'EOF'
process.stdout.write('["himmel-bus"]\n');
EOF
cat > "$bus_stub" <<'EOF'
#!/usr/bin/env bash
[ "$1" = status ] && [ "$2" = "${BUS_STUB_NAME:-}" ] && { echo "${BUS_STUB_STATE:-gone}"; exit 0; }
exit 1
EOF
chmod +x "$bus_stub"
rc_bus_re=0
out_bus_re="$(BUS_STUB_NAME="$(basename "$docA" .md)" BUS_STUB_STATE=gone CHIEF_BUS_PROFILES_MJS="$prof_stub" CHIEF_BUS_CLI="$bus_stub" chief start "$docA" --dry-run 2>&1)" || rc_bus_re=$?
check "4d start refuses a previously bound bus session" "$([ "$rc_bus_re" -ne 0 ] && echo refused || echo allowed)" "refused"
check "4d start refusal directs operator to chief.sh recover" "$(printf '%s\n' "$out_bus_re" | grep -c 'already bound.*chief.sh recover')" "1"

mkdir -p "${docA}.tok.tmp"
rc_ro=0
out_ro="$(chief start "$docA" 2>&1)" || rc_ro=$?
rmdir "${docA}.tok.tmp"
check "4e start fails when release token cannot be written back to handover page" "$([ "$rc_ro" -ne 0 ] && echo failed || echo ok)" "failed"
check "4e failed token write releases the acquired queue lock" "$(HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1; echo $?)" "0"
check "4e failed token write reports token record error" "$(printf '%s\n' "$out_ro" | grep -c 'could not record release token')" "1"

doc_legacy="$root/tester/demo/DEMO-nextleg-${today}Z-chief.md"
cat > "$doc_legacy" <<EOF
# Z — CHIEF — successor to none

> Handover root: **\`${root}\`**; bucket **\`demo\`** (at \`${root}/tester/demo\`); you ship from and always run in **\`${fixture_repo}\`**.

## ACTION ZERO

8. **The queue lock on THIS document.** Its release token is:

   \`\`\`text
   old-legacy-token
   \`\`\`
EOF
rc_leg=0
out_leg="$(chief start "$doc_legacy" 2>&1)" || rc_leg=$?
tok_leg="$(token_of "$out_leg")"
check "4f start updates old template 'Its release token is:' block" "$rc_leg:$(grep -cF "$tok_leg" "$doc_legacy"):$(grep -cF 'old-legacy-token' "$doc_legacy")" "0:1:0"
HANDOVER_DIR="$root" bash "$QL" release "$doc_legacy" "$tok_leg" >/dev/null 2>&1

doc_notok="$root/tester/demo/DEMO-nextleg-${today}Y-chief.md"
cat > "$doc_notok" <<'EOF'
# Y — CHIEF — successor to none

1. **One chief per page (queue lock).** Release token:

   Missing fence here; unrelated fenced block follows later.

   ```text
   keep-this-unrelated-block
   ```
EOF
rc_notok=0
out_notok="$(chief start "$doc_notok" 2>&1)" || rc_notok=$?
check "4g start fails closed when release token label has no adjacent fenced block" "$([ "$rc_notok" -ne 0 ] && echo failed || echo ok)" "failed"
check "4g missing adjacent token block releases the acquired queue lock" "$(HANDOVER_DIR="$root" bash "$QL" status "$doc_notok" >/dev/null 2>&1; echo $?)" "0"
check "4g missing adjacent token block leaves unrelated fenced block intact" "$(grep -cF 'keep-this-unrelated-block' "$doc_notok")" "1"
check "4g missing adjacent token block reports token record error" "$(printf '%s\n' "$out_notok" | grep -c 'could not record release token')" "1"

foreign="$tmp/outside-app"
mkdir -p "$foreign"
git init -q "$foreign"
out_proj="$(chief new --project "$foreign" 2>&1)"
rc_proj=$?
check "5 new with --project succeeds for outside repo" "$rc_proj" "0"
docP="$(printf '%s\n' "$out_proj" | sed -n 's/^doc: //p')"
tokP="$(token_of "$out_proj")"
check "5 --project derives handover folder from outside repo" "$(dirname "$docP")" "$root/tester/outside-app"
check "5 --project records outside repo path in handover page" "$(grep -cF "$foreign" "$docP")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docP" "$tokP" >/dev/null 2>&1

rc_ung=0
out_ung="$(UNGUARDED_LAUNCH_OK=0 chief start "$docP" 2>&1)" || rc_ung=$?
check "5b start inherits recorded --project and enforces guard when UNGUARDED_LAUNCH_OK=0" "$rc_ung" "18"
check "5b unguarded start names the refused folder" "$(printf '%s\n' "$out_ung" | grep -c 'refusing to launch')" "1"

out_sp="$(chief start "$docP" 2>&1)"
rc_sp=$?
check "5c start on outside-project page succeeds with guard override" "$rc_sp" "0"
check "5c start prints inherited project path" "$(printf '%s\n' "$out_sp" | grep -cFx "project: $foreign")" "1"
tokSP="$(token_of "$out_sp")"
HANDOVER_DIR="$root" bash "$QL" release "$docP" "$tokSP" >/dev/null 2>&1

cat > "$docP" <<EOF
# A — CHIEF — successor to none

> Session: **\`OUTSIDEAPP-nextleg-${today}A-chief\`**. Handover root: **\`${root}\`**;
> bucket **\`outside-app\`** (at \`${root}/tester/outside-app\`); you ship from and always run in
> **\`${fixture_repo}\`**. The project this console is FOR is **\`${foreign}\`**.

## Live state

workers: \`N1:A-N1-1111aaaa:tok-n1:101\` \`N2:A-N2-2222bbbb:tok-n2:102\`
lockless: N9 (codex) ${tmp}/n9.md
queue: APP-42 open PR 99 | APP-43 queued
last GO: 98:deadbeef
acked: none
board: none
tracker: none
epics: APP-10=2
decisions: ship short chief first
priority: APP-42 APP-43

## Current direction

Keep APP-42 moving and start APP-43 once N1 lands.

## Results (newest at the bottom)
EOF
printf '{"schema":1,"workers":[{"label":"N1","doc":"%s/n1.md","lane":"claude","added":"2026-12-31T01:00:00Z"},{"label":"N2","doc":"%s/n2.md","lane":"codex","added":"2026-12-31T01:05:00Z"}]}\n' "$tmp" "$tmp" > "${docP%.md}.fleet.json"

rm -rf "$tmp/dry-rec-work"
rc_rdry=0
out_rdry="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/dry-rec-work" bash "$C" recover "$docP" --dry-run ) 2>&1 )" || rc_rdry=$?
check "6 recover --dry-run succeeds" "$rc_rdry" "0"
docP_next_dry="$(printf '%s\n' "$out_rdry" | sed -n 's/^would-doc: //p')"
check "6 recover --dry-run does not create next page" "$([ ! -e "$docP_next_dry" ] && echo clean)" "clean"
check "6 recover --dry-run does not create work dir" "$([ ! -e "$tmp/dry-rec-work" ] && echo clean || echo created)" "clean"

rc_rec_live=0
out_rec_live="$(BUS_STUB_NAME="$(basename "$docP" .md)" BUS_STUB_STATE=live CHIEF_BUS_CLI="$bus_stub" chief recover "$docP" 2>&1)" || rc_rec_live=$?
check "6b recover refuses when predecessor is still live on the bus even without bus profile opt-in" "$([ "$rc_rec_live" -ne 0 ] && echo refused || echo allowed)" "refused"
check "6b bus-live refusal names bus session still live" "$(printf '%s\n' "$out_rec_live" | grep -c 'bus session .* is still live')" "1"

rc_rec=0
out_rec="$(BUS_STUB_NAME="$(basename "$docP" .md)" BUS_STUB_STATE=gone CHIEF_BUS_PROFILES_MJS="$prof_stub" CHIEF_BUS_CLI="$bus_stub" chief recover "$docP" 2>&1)" || rc_rec=$?
check "7 recover succeeds without chief-kit" "$rc_rec" "0"
docP2="$(printf '%s\n' "$out_rec" | sed -n 's/^doc: //p')"
tokP2="$(token_of "$out_rec")"
check "7 recover writes next handover page in the same handover folder" "$(dirname "$docP2")" "$(dirname "$docP")"
check "7 recover bumps letter to B" "$(basename "$docP2")" "OUTSIDEAPP-nextleg-${today}B-chief.md"
bt="$(printf '\140')"
want_workers="workers: ${bt}N1:A-N1-1111aaaa:tok-n1:101${bt} ${bt}N2:A-N2-2222bbbb:tok-n2:102${bt}"
check "7 recover carries running workers verbatim" "$(grep -cF "$want_workers" "$docP2")" "1"
check "7 recover carries lockless row verbatim" "$(grep -cF "lockless: N9 (codex) ${tmp}/n9.md" "$docP2")" "1"
check "7 recover carries open work queue verbatim" "$(grep -cF 'queue: APP-42 open PR 99 | APP-43 queued' "$docP2")" "1"
check "7 recover carries epics, decisions, priority" "$(grep -cE '^(epics: APP-10=2|decisions: ship short chief first|priority: APP-42 APP-43)$' "$docP2")" "3"
check "7 recover carries Current direction" "$(grep -cF 'Keep APP-42 moving and start APP-43 once N1 lands.' "$docP2")" "1"
check "7 recover preserves outside --project in recovered page" "$(grep -cF "$foreign" "$docP2")" "1"
check "7 recover carries both fleet manifest workers with lane and added" "$(jq -r '[.workers[] | "\(.label):\(.lane):\(.added)"] | join(",")' "${docP2%.md}.fleet.json")" "N1:claude:2026-12-31T01:00:00Z,N2:codex:2026-12-31T01:05:00Z"
check "7 recover links bus predecessor on launch line" "$(printf '%s\n' "$out_rec" | grep -c -- "--predecessor $(basename "$docP" .md)")" "1"
check "7 recover writes predecessor handover relay file" "$(cat "$BRIDGE_ROOT/consoles/$(basename "$docP" .md).md.handover" 2>/dev/null)" "$(basename "$docP2" .md)"
check "7 recover acquires queue lock on recovered page" "$([ -n "$tokP2" ] && echo yes)" "yes"
check "7 recover writes no unresolved placeholders" "$(grep -c '{{' "$docP2")" "0"

rc_rec_twice=0
out_rec_twice="$(chief recover "$docP" 2>&1)" || rc_rec_twice=$?
check "7a recovering the same predecessor twice is refused" "$([ "$rc_rec_twice" -ne 0 ] && echo refused || echo allowed)" "refused"
check "7a double-recovery refusal names already recovered" "$(printf '%s\n' "$out_rec_twice" | grep -c 'already recovered')" "1"
rc_start_old=0
out_start_old="$(chief start "$docP" 2>&1)" || rc_start_old=$?
check "7a starting an already-recovered predecessor is refused" "$([ "$rc_start_old" -ne 0 ] && echo refused || echo allowed)" "refused"
check "7a starting an already-recovered predecessor names already recovered" "$(printf '%s\n' "$out_start_old" | grep -c 'already recovered')" "1"

rc_rec_dup=0
out_rec_dup="$(chief start "$docP2" 2>&1)" || rc_rec_dup=$?
check "7b second start on recovered page is refused while lock is held" "$([ "$rc_rec_dup" -ne 0 ] && echo refused || echo allowed)" "refused"
check "7b recovered-page duplicate refusal names the held queue lock" "$(printf '%s\n' "$out_rec_dup" | grep -c 'queue lock is already held')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docP2" "$tokP2" >/dev/null 2>&1

rc_unb=0
out_unb="$(BUS_STUB_NAME="$(basename "$docP2" .md)" BUS_STUB_STATE=unbound CHIEF_BUS_PROFILES_MJS="$prof_stub" CHIEF_BUS_CLI="$bus_stub" chief start "$docP2" --dry-run 2>&1)" || rc_unb=$?
check "7b start on unbound successor page succeeds" "$rc_unb" "0"
check "7b start on unbound successor page preserves --predecessor on bus launch" "$(printf '%s\n' "$out_unb" | grep -c -- "--predecessor $(basename "$docP" .md)")" "1"

docP2_fill="$tmp/OUTSIDEAPP-nextleg-${today}C-chief.md"
sed '1s/$/ (fill signal 45 %)/' "$docP2" > "$docP2_fill"
rc_unb_fill=0
out_unb_fill="$(BUS_STUB_NAME="$(basename "$docP2_fill" .md)" BUS_STUB_STATE=unbound CHIEF_BUS_PROFILES_MJS="$prof_stub" CHIEF_BUS_CLI="$bus_stub" chief start "$docP2_fill" --dry-run 2>&1)" || rc_unb_fill=$?
check "7b start on older fill-signal successor heading preserves --predecessor" "$rc_unb_fill:$(printf '%s\n' "$out_unb_fill" | grep -c -- "--predecessor $(basename "$docP" .md)")" "0:1"

mkdir -p "$(dirname "$docP2")/specs/decisions"
printf '# Current direction, full text\nRuling 1 verbatim.\n' > "$(dirname "$docP2")/specs/decisions/chief-direction-2026-12-31.md"
awk '
    $0 == "## Current direction" { print; print ""; print "Full original text: specs/decisions/chief-direction-2026-12-31.md"; next }
    { print }
' "$docP2" > "$docP2.tmp" && mv "$docP2.tmp" "$docP2"
mkdir -p "$root/tester/conflict-app/specs/decisions"
printf '# Current direction, full text\nConflicting ruling.\n' > "$root/tester/conflict-app/specs/decisions/chief-direction-2026-12-31.md"
rc_xbc=0
out_xbc="$(chief recover "$docP2" --bucket conflict-app 2>&1)" || rc_xbc=$?
check "7c cross-bucket recover refuses conflicting direction companion" "$([ "$rc_xbc" -ne 0 ] && echo refused || echo allowed)" "refused"
check "7c cross-bucket conflict names the companion file" "$(printf '%s\n' "$out_xbc" | grep -c 'already exists with different text')" "1"
out_xb="$(chief recover "$docP2" --bucket moved-app 2>&1)"
rc_xb=$?
docXB="$(printf '%s\n' "$out_xb" | sed -n 's/^doc: //p')"
tokXB="$(token_of "$out_xb")"
check "7c cross-bucket recover succeeds" "$rc_xb" "0"
check "7c cross-bucket recover copies direction companion file" "$([ -f "$(dirname "$docXB")/specs/decisions/chief-direction-2026-12-31.md" ] && grep -c 'Ruling 1 verbatim.' "$(dirname "$docXB")/specs/decisions/chief-direction-2026-12-31.md")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docXB" "$tokXB" >/dev/null 2>&1

reg_file="$tmp/collision-registry.json"
mkdir -p "$tmp/other/outside-app"
printf '{"repos":{"outside-app":{"path":"%s/other/outside-app","jira_project":"OTHER"}}}\n' "$tmp" > "$reg_file"
out_col_new="$(HANDOVER_REGISTRY="$reg_file" chief new --project "$foreign" --bucket custom-app 2>&1)"
rc_col_new=$?
docCol="$(printf '%s\n' "$out_col_new" | sed -n 's/^doc: //p')"
tokCol="$(token_of "$out_col_new")"
check "7d collision outside-project new with --bucket succeeds" "$rc_col_new" "0"
HANDOVER_DIR="$root" bash "$QL" release "$docCol" "$tokCol" >/dev/null 2>&1
out_col_start="$(HANDOVER_REGISTRY="$reg_file" chief start "$docCol" 2>&1)"
rc_col_start=$?
tokColS="$(token_of "$out_col_start")"
check "7d plain start on collision outside-project page inherits recorded bucket" "$rc_col_start" "0"
HANDOVER_DIR="$root" bash "$QL" release "$docCol" "$tokColS" >/dev/null 2>&1
out_col_rec="$(HANDOVER_REGISTRY="$reg_file" chief recover "$docCol" 2>&1)"
rc_col_rec=$?
docCol2="$(printf '%s\n' "$out_col_rec" | sed -n 's/^doc: //p')"
tokCol2="$(token_of "$out_col_rec")"
check "7d plain recover on collision outside-project page inherits recorded bucket" "$rc_col_rec" "0"
HANDOVER_DIR="$root" bash "$QL" release "$docCol2" "$tokCol2" >/dev/null 2>&1

rc_other_p=0
out_other_p="$(HANDOVER_REGISTRY="$reg_file" chief recover "$docCol2" --project "$foreign" --dry-run 2>&1)" || rc_other_p=$?
check "7e explicit --project without --bucket does not inherit old page bucket to bypass collision check" "$([ "$rc_other_p" -ne 0 ] && echo refused || echo allowed)" "refused"
check "7e explicit --project collision names the registry collision" "$(printf '%s\n' "$out_other_p" | grep -c 'collides with the registered project')" "1"

other_proj="$tmp/second-project"
mkdir -p "$other_proj"
git init -q "$other_proj"
out_other_nc="$(chief recover "$docCol2" --project "$other_proj" --dry-run 2>&1)"
rc_other_nc=$?
check "7f recover with noncolliding --project without --bucket succeeds" "$rc_other_nc" "0"
check "7f recover with noncolliding --project targets the new project's bucket dir" "$(printf '%s\n' "$out_other_nc" | grep -cFx "would-handover-dir: $root/tester/second-project")" "1"

rc_imp_ung=0
UNGUARDED_LAUNCH_OK=0 chief recover --bucket custom-app --prefix CUSTOMAPP --dry-run >/dev/null 2>&1 || rc_imp_ung=$?
check "7g recover via --bucket/--prefix without explicit page inherits outside --project and enforces launch guard" "$rc_imp_ung" "18"
out_imp_rec="$(chief recover --bucket custom-app --prefix CUSTOMAPP 2>&1)"
rc_imp_rec=$?
docCol3="$(printf '%s\n' "$out_imp_rec" | sed -n 's/^doc: //p')"
tokCol3="$(token_of "$out_imp_rec")"
check "7g recover via --bucket/--prefix without explicit page preserves outside --project in successor" "$rc_imp_rec:$(grep -cF "$foreign" "$docCol3")" "0:1"
HANDOVER_DIR="$root" bash "$QL" release "$docCol3" "$tokCol3" >/dev/null 2>&1

rc_miss=0
out_miss="$(chief start "$tmp/no-such-page.md" 2>&1)" || rc_miss=$?
check "8 start refuses missing handover page" "$rc_miss" "1"
check "8 start missing page names missing handover page" "$(printf '%s\n' "$out_miss" | grep -c 'handover page does not exist or is not readable')" "1"

rc_noarg=0
out_noarg="$(chief start 2>&1)" || rc_noarg=$?
check "8b start without path exits 1" "$rc_noarg" "1"
check "8b start without path names missing path argument" "$(printf '%s\n' "$out_noarg" | grep -c 'start requires a handover page path')" "1"

for cmd_verb in new start recover; do
    check "9 .claude/commands/chief.md documents /chief $cmd_verb" "$(grep -cF "/chief $cmd_verb" "$REPO_REAL/.claude/commands/chief.md")" "1"
    check "9 plugin commands/chief.md documents /chief $cmd_verb" "$(grep -cF "/chief $cmd_verb" "$REPO_REAL/marketplace/plugins/himmel-ops/commands/chief.md")" "1"
done

if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "$fails FAILED"
    exit 1
fi
