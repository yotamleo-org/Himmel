#!/usr/bin/env bash
# test-assert-provenance.sh — hermetic coverage for lib/assert-provenance.sh and seed-provenance.sh against a scratch HOME.
# Platform guard (linux-only): the scripts under test are guest (Ubuntu) scripts. Usage: bash scripts/vm/test-assert-provenance.sh
# No pipefail: every assert is `producer | grep -q`.
set -u

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/vm/lib"
[ "$(uname -s)" = Linux ] || { echo "SKIP: linux-only"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-assert-prov.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
has() { if grep -qE "$2" <<<"$OUT"; then pass "$1"; else fail_case "$1 (no line matching: $2)"; printf '%s\n' "$OUT" | grep -E "${3:-CHECK}" | head -n 12 | sed 's/^/    /'; fi; }
hasnt() { if grep -qE "$2" <<<"$OUT"; then fail_case "$1 (unexpected line matching: $2)"; grep -E "$2" <<<"$OUT" | head -n 3 | sed 's/^/    /'; else pass "$1"; fi; }

FAKEBIN="$WORK/bin"
mkdir -p "$FAKEBIN"
cat >"$FAKEBIN/crontab" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -l) [ -s "$FAKE_CRON" ] || { echo "no crontab for tester" >&2; exit 1; }; cat "$FAKE_CRON" ;;
    -) cat >"$FAKE_CRON" ;;
    *) exit 2 ;;
esac
EOF
cat >"$FAKEBIN/systemctl" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "--user show-environment" ] && exit "${FAKE_SYSTEMD_MANAGER_RC:-1}"
exit 1
EOF
cat >"$FAKEBIN/systemd-analyze" <<'EOF'
#!/usr/bin/env bash
exit "${FAKE_SYSTEMD_ANALYZE_RC:-0}"
EOF
chmod +x "$FAKEBIN"/*

H="$WORK/home"
LB="$WORK/lib"
INV="$WORK/inv"
export FAKE_CRON="$WORK/cron"

sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
inv() {
    local l="$1" t="$2" p="$3" c="${4-x}"
    printf '%s\t644\t1\t%s\t%s\n' "$t" "$p" "${5:-}" >>"$INV/inv-$l/home.meta"
    [ "$t" != f ] || printf '%s  %s\n' "$(sha "$c")" "$p" >>"$INV/inv-$l/home.sha"
}
drop() {
    local l="$1" f
    for f in home.meta home.sha; do grep -vF "$2" "$INV/inv-$l/$f" >"$INV/inv-$l/$f.new"; mv "$INV/inv-$l/$f.new" "$INV/inv-$l/$f"; done
}
both() { local ls="$1"; shift; local l; for l in $ls; do inv "$l" "$@"; done; }

fresh() {
    rm -rf "$H" "$LB" "$INV" "$FAKE_CRON"
    mkdir -p "$H/.claude" "$LB/seed-state" "$INV/inv-A" "$INV/inv-B" "$INV/inv-C"
    local l; for l in A B C; do : >"$INV/inv-$l/home.meta"; : >"$INV/inv-$l/home.sha"; done
    cp "$LIB/assert-provenance.sh" "$LIB/seed-provenance.sh" "$LB/"
    echo '{}' >"$LB/seed-state/settings.json"; echo '{}' >"$H/.claude/settings.json"
    : >"$LB/seed-state/crontab.txt"; echo disabled >"$LB/seed-state/mine-enabled.txt"
    printf '%s\n' "$H/.claude.json" >"$LB/seeded.list"
    : >"$LB/state.list"
    both "A B C" f "$H/.claude.json" cj
    : >"$FAKE_CRON"
}
run_assert() {
    OUT=$(HOME="$H" PATH="$FAKEBIN:$PATH" INV_BASE="$INV" HIMMEL_RT_GUEST=1 RT_PROFILE="$1" RT_PURGE="$2" RT_QMD="${3:-0}" bash "$LB/assert-provenance.sh" 2>&1)
    RC=$?
}

TG="$H/.claude/channels/telegram" BR="$H/.claude/handover/bridge"
state_world() {
    local d
    for d in "$TG" "$BR"; do both "A B" d "$d"; done
    both "A B" f "$TG/.env" tok; both "A B" f "$TG/access.json" acc; both "A B" f "$BR/state.json" st
    printf '%s\n' "$TG" "$TG/.env" "$TG/access.json" "$BR" "$BR/state.json" >"$LB/state.list"
}
state_kept_at_c() {
    local d
    for d in "$TG" "$BR"; do inv C d "$d"; done
    inv C f "$TG/.env" tok; inv C f "$TG/access.json" acc; inv C f "$BR/state.json" st
}

fresh; state_world; state_kept_at_c
run_assert core 0
has "plain: state kept passes (.env)" 'CHECK state too-much PASS state-kept:~/.claude/channels/telegram/.env '
has "plain: state kept passes (bridge dir)" 'CHECK state too-much PASS state-kept:~/.claude/handover/bridge '
hasnt "plain: no purged-state line" 'state-purged'
hasnt "plain: state is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/.claude/(channels|handover)'

fresh; state_world
both C d "$TG"; inv C f "$TG/access.json" acc
run_assert core 0
has "plain: a removed state file is too-much" 'CHECK state too-much FAIL state-kept:~/.claude/channels/telegram/.env '
has "plain: a removed state dir is too-much" 'CHECK state too-much FAIL state-kept:~/.claude/handover/bridge '
has "plain: a kept state file passes" 'CHECK state too-much PASS state-kept:~/.claude/channels/telegram/access.json '

fresh; state_world; state_kept_at_c
sed -i "s#^.*  $TG/.env\$#$(sha changed)  $TG/.env#" "$INV/inv-C/home.sha"  # gnu-ok: linux-only suite (uname guard at the top)
run_assert core 0
has "plain: a changed state file is too-much" 'CHECK state too-much FAIL state-kept:~/.claude/channels/telegram/.env '

fresh; state_world
run_assert core 1
has "purge: state gone passes (.env)" 'CHECK state too-little PASS state-purged:~/.claude/channels/telegram/.env '
has "purge: state gone passes (bridge dir)" 'CHECK state too-little PASS state-purged:~/.claude/handover/bridge '
hasnt "purge: purged state is not a too-much residue" 'CHECK residue too-much FAIL gone:~/.claude/(channels|handover)'
hasnt "purge: no state-kept line" 'state-kept'

fresh; state_world; state_kept_at_c
run_assert core 1
has "purge: a surviving state file is too-little" 'CHECK state too-little FAIL state-purged:~/.claude/channels/telegram/.env '
has "purge: a surviving state dir is too-little" 'CHECK state too-little FAIL state-purged:~/.claude/handover/bridge '

fresh; rm -f "$LB/state.list"
run_assert core 0
if [ "$RC" -eq 2 ] && grep -q 'missing input .*state.list' <<<"$OUT"; then pass "a missing state.list is rc 2"; else fail_case "a missing state.list is rc 2 (rc=$RC)"; fi

fresh; : >"$INV/inv-C/home.meta"; : >"$INV/inv-C/home.sha"
run_assert core 0
has "claude.json deleted is too-much" 'CHECK identity too-much FAIL claude-json-restored '
hasnt "claude.json deleted is not tagged identity" 'CHECK identity identity FAIL claude-json-restored '
fresh
sed -i "s#^.*  $H/.claude.json\$#$(sha other)  $H/.claude.json#" "$INV/inv-C/home.sha"  # gnu-ok: linux-only suite (uname guard at the top)
run_assert core 0
has "claude.json rewritten stays identity" 'CHECK identity identity FAIL claude-json-restored '

STUBS="$H/.local/bin"
stub_world() {
    both "A B C" d "$STUBS"
    both "A B C" f "$STUBS/qmd" qmdstub; both "A B C" f "$STUBS/graphify" gfystub
    printf '%s\n' "$STUBS/qmd" "$STUBS/graphify" >>"$LB/seeded.list"
    mkdir -p "$STUBS"; printf '#!/bin/sh\nexit 0\n' >"$STUBS/qmd"; cp "$STUBS/qmd" "$STUBS/graphify"; chmod +x "$STUBS"/*
}
fresh; stub_world
run_assert all 0
has "all: a surviving qmd stub passes" 'CHECK stub too-much PASS user-stub-qmd-survives '
has "all: a surviving graphify stub passes" 'CHECK stub too-much PASS user-stub-graphify-survives '
has "all: the stubs are byte-identity checked as the user's own" 'CHECK identity identity PASS seeded:~/.local/bin/qmd '
hasnt "all: the stubs are not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/.local/bin'

fresh; stub_world; rm -f "$STUBS/qmd"
drop C "$STUBS/qmd"
run_assert all 0
has "all: a removed qmd stub is too-much" 'CHECK stub too-much FAIL user-stub-qmd-survives '
has "all: a removed qmd stub also fails the identity set" 'CHECK identity too-much FAIL seeded:~/.local/bin/qmd '
fresh; stub_world
run_assert core 0
hasnt "plain profile: no stub check" 'user-stub-'

UD="$H/.config/systemd/user"
fresh
both "A B C" f "$UD/kept.service" unit
mkdir -p "$UD"; echo unit >"$UD/kept.service"
run_assert core 0
has "a user unit present at A is not 'left behind'" 'CHECK removal too-little PASS user-units-removed '
fresh
both "A B C" f "$UD/kept.service" unit; inv C f "$UD/himmel-qmd.service" new
mkdir -p "$UD"; echo unit >"$UD/kept.service"; echo new >"$UD/himmel-qmd.service"
run_assert core 0
has "a unit new since A is left behind" 'CHECK removal too-little FAIL user-units-removed .*himmel-qmd.service'

UB="$H/.himmel/uninstall" PB="$H/.himmel/provenance-backups"
fresh
inv C d "$UB"; inv C f "$UB/bundle.json" bj
inv C d "$PB"; inv C f "$PB/provenance.jsonl.bak" bak
run_assert core 0
hasnt "plain: the uninstall bundle is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.himmel/uninstall'
hasnt "plain: provenance-backups is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.himmel/provenance-backups'

NU="$H/.npm/_update-notifier-last-checked" PSG="$H/proj/scripts/guardrails" PSL="$H/proj/scripts/lib" CX="$H/.codex"
fresh
inv C f "$NU" ts
inv C d "$PSG"; inv C d "$PSL"
inv C d "$CX"
run_assert core 0
hasnt "plain: npm update-notifier file is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.npm/_update-notifier-last-checked'
hasnt "plain: emptied proj/scripts/guardrails is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/proj/scripts/guardrails'
hasnt "plain: emptied proj/scripts/lib is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/proj/scripts/lib'
hasnt "plain: the ~/.codex directory itself is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.codex —'

fresh
inv C d "$H/.cache/uv"; inv C f "$H/.cache/uv/x" u
inv C d "$H/.himmel/state"; inv C d "$H/.himmel/state/config-audit"; inv C f "$H/.himmel/state/config-audit/stray" s
run_assert core 0
hasnt "plain: the shared uv cache is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.cache/uv'
hasnt "plain: the kept state folder is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.himmel/state —'
has "plain: a foreign file beside kept state is listed by its path" '^PATH residue left ~/\.himmel/state/config-audit/stray$'

LSH="$H/.local/share/himmel"
fresh
inv C d "$LSH"
run_assert core 0
hasnt "plain: the tarball-installed himmel tree is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.local/share/himmel'

VLT="$H/luna"
fresh
inv C d "$VLT"; inv C f "$VLT/index.md" seed
run_assert all 0
hasnt "all: the seeded vault is not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/luna'
fresh
inv C d "$VLT"; inv C f "$VLT/index.md" seed
run_assert core 0
has "core: the same leftover at ~/luna is not exempted" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/luna'

PL="$H/.claude/plugins" MK="$H/.claude/plugins/marketplaces"
OFF="$MK/claude-plugins-official" OBS="$MK/obsidian-skills"
cli_world() {
    fresh
    mkdir -p "$PL"
    printf '%s\n' \
        '{"op":"install-begin"}' \
        '{"kind":"marketplace","op":"register","unit":"claude-plugins-official","preexisted":true}' \
        '{"kind":"marketplace","op":"register","unit":"obsidian-skills","preexisted":false}' \
        '{"kind":"marketplace","op":"register","unit":"obsidian-skills","preexisted":true}' \
        '{"kind":"plugin","op":"register","unit":"codex@openai-codex","preexisted":false,"cli_scope":"user"}' \
        '{"kind":"plugin","op":"register","unit":"context7@claude-plugins-official","preexisted":false,"cli_scope":"project","project_path":"/p"}' \
        '{"kind":"plugin","op":"register","unit":"context7@claude-plugins-official","preexisted":true,"cli_scope":"user"}' \
        '{"op":"install-end","status":"ok"}' >"$LB/ledger-B.jsonl"
    both "A B C" d "$PL"; both "A B C" d "$MK"
    if [ "$1" = 1 ]; then
        inv A d "$OFF"; inv A d "$OFF/.claude-plugin"; inv A f "$OFF/.claude-plugin/marketplace.json" seed
        printf '%s\n' "$OFF/.claude-plugin/marketplace.json" >>"$LB/seeded.list"
    fi
    both "B C" d "$OFF"; both "B C" d "$OFF/.claude-plugin"
    both "B C" f "$OFF/.claude-plugin/marketplace.json" fetched; both "B C" f "$OFF/README.md" r
    inv B d "$OBS"; inv B f "$OBS/README.md" o
    both "B C" f "$H/.claude.json.lock" l
    both "B C" d "$H/.claude/backups"; both "B C" f "$H/.claude/backups/.claude.json.backup.1790271492607" b
    both "B C" f "$PL/.last_inuse_sweep" s
    both "B C" f "$PL/known_marketplaces.json" k; both "B C" f "$PL/installed_plugins.json" i
    echo '{"claude-plugins-official":{}}' >"$PL/known_marketplaces.json"
    echo '{"version":2,"plugins":{"context7@claude-plugins-official":[{"scope":"user"}]}}' >"$PL/installed_plugins.json"
}
cli_world 1
run_assert core 0
for p in '\.claude\.json\.lock' '\.claude/backups' '\.claude/plugins/\.last_inuse_sweep' '\.claude/plugins/known_marketplaces\.json' '\.claude/plugins/installed_plugins\.json' '\.claude/plugins/marketplaces'; do
    hasnt "cli: ~/${p//\\/} is not residue" "CHECK residue [a-z-]+ FAIL [a-z]+:~/$p"
done
has "cli: the refreshed official marketplace.json (registered at A) is exempt, not compared" 'CHECK identity identity PASS seeded:~/\.claude/plugins/marketplaces/claude-plugins-official/\.claude-plugin/marketplace\.json — '
has "cli: the CLI writes and marketplace clones are not unrecorded" 'CHECK ledger ledger PASS no-unrecorded-write '
has "cli: the CLI registries name nothing himmel registered" 'CHECK semantic too-little PASS cli-registries-clean '
cli_world 1
both "B C" f "$PL/himmel-stray.json" x
both "B C" f "$H/.claude/backups/stray.txt" x
run_assert core 0
has "cli neg: a file planted in ~/.claude/plugins is residue" 'CHECK residue too-little FAIL left:~/\.claude/plugins/himmel-stray\.json '
has "cli neg: a file planted in ~/.claude/backups is residue" 'CHECK residue too-little FAIL left:~/\.claude/backups/stray\.txt '
has "cli neg: the planted files are unrecorded writes" 'CHECK ledger ledger FAIL no-unrecorded-write — 2 path'
cli_world 1
inv C d "$OBS"; inv C f "$OBS/README.md" o
run_assert core 0
has "cli neg: a himmel-registered marketplace clone left at C is residue" 'CHECK residue too-little FAIL left:~/\.claude/plugins/marketplaces '
cli_world 0
run_assert core 0
has "cli neg: the official clone is residue when it was not registered at A" 'CHECK residue too-little FAIL left:~/\.claude/plugins/marketplaces '
cli_world 1
echo '{"claude-plugins-official":{},"obsidian-skills":{}}' >"$PL/known_marketplaces.json"
echo '{"version":2,"plugins":{"codex@openai-codex":[{"scope":"user"}],"context7@claude-plugins-official":[{"scope":"user"},{"scope":"project","projectPath":"/p"}]}}' >"$PL/installed_plugins.json"
run_assert core 0
has "cli neg: a registry still naming himmel's marketplace and plugins fails" 'CHECK semantic too-little FAIL cli-registries-clean — left: obsidian-skills codex@openai-codex context7@claude-plugins-official\(project\)'
cli_world 1
echo '{"version":2,"plugins":{"context7@claude-plugins-official":[{"scope":"user"},{"scope":"project","projectPath":"/other"}]}}' >"$PL/installed_plugins.json"
run_assert core 0
has "cli: another project's install of a plugin himmel added is not ours" 'CHECK semantic too-little PASS cli-registries-clean '

cj_world() {
    fresh
    sed -i "s#^.*  $H/.claude.json\$#$(sha other)  $H/.claude.json#" "$INV/inv-C/home.sha"  # gnu-ok: linux-only suite (uname guard at the top)
    jq -n --arg o "$H/other-project" '{numStartups: 3, userID: "seed-user", theme: "dark", projects: {($o): {hasTrustDialogAccepted: true, allowedTools: []}}}' \
        >"$LB/seed-state/claude.json"
    jq --arg p "$H/proj" "$1" "$LB/seed-state/claude.json" >"$H/.claude.json"
}
cj_world '. + {firstStartTime: "t", firstStartVersion: "2", hasResetAutoModeOptInForDefaultOffer: true, machineID: "m", migrationVersion: 14, opusProMigrationComplete: true, seenNotifications: {}, sonnet1m45MigrationComplete: true, userID: "cli-id"}'
run_assert core 0
has "claude.json: only CLI-owned keys differ from A -> PASS" 'CHECK identity identity PASS claude-json-restored '
# shellcheck disable=SC2016  # $p is a jq --arg, bound in cj_world
cj_world '.projects[$p] = {}'
run_assert core 0
has "claude.json neg: a left-over projects entry fails, naming it" 'CHECK identity identity FAIL claude-json-restored — .* at: projects\..*/proj=null->\{\}$'
cj_world '.theme = "light"'
run_assert core 0
has "claude.json neg: a changed user key fails, naming it" 'CHECK identity identity FAIL claude-json-restored — .* at: theme=null->"light"$'

cj_world '.declinedPlugins = ["x@himmel","y@himmel"]'
run_assert core 0
has "claude.json: the himmel plugins the CLI records as declined -> PASS" 'CHECK identity identity PASS claude-json-restored '
cj_world '.declinedPlugins = ["q@other"]'
printf '%s\n' '{"kind":"plugin","op":"register","unit":"q@other","preexisted":false,"cli_scope":"user"}' >>"$LB/ledger-B.jsonl"
run_assert core 0
has "claude.json: a plugin himmel installed, recorded as declined -> PASS" 'CHECK identity identity PASS claude-json-restored '
cj_world '.declinedPlugins = ["x@himmel","z@other"]'
run_assert core 0
has "claude.json neg: a declined plugin of another marketplace fails, naming it" 'CHECK identity identity FAIL claude-json-restored — .* at: declinedPlugins\.0=null->"z@other"$'

cj_world 'del(.theme)'
run_assert core 0
has "claude.json: a key the CLI dropped at its default value -> PASS" 'CHECK identity identity PASS claude-json-restored '
cj_world 'del(.numStartups)'
run_assert core 0
has "claude.json neg: a dropped key that was NOT at its CLI default fails" 'CHECK identity identity FAIL claude-json-restored — .* at: numStartups=3->null$'

set_world() {
    fresh
    jq -n '{mcpServers: {m: {command: "x"}}, env: {A: "1"}}' >"$LB/seed-state/settings.json"
    jq "$1" "$LB/seed-state/settings.json" >"$H/.claude/settings.json"
    printf '%s\n' "$H/.claude/settings.json" >>"$LB/seeded.list"
    inv A f "$H/.claude/settings.json" a; inv C f "$H/.claude/settings.json" c
}
set_world '{env: .env, mcpServers: .mcpServers}'
run_assert core 0
has "settings: only the CLI's key order changed -> PASS" 'CHECK identity identity PASS seeded:~/\.claude/settings\.json — '
set_world '{env: {A: "2"}, mcpServers: .mcpServers}'
run_assert core 0
has "settings neg: a changed value still fails, naming it" 'CHECK identity identity FAIL seeded:~/\.claude/settings\.json — .* at: env\.A="1"->"2"$'

fresh
printf '{"op":"create","kind":"file","path":"%s"}\n' "$H/.claude/himmel/install-profile.json" >"$LB/ledger-B.jsonl"
inv B d "$H/.claude/himmel"; inv B f "$H/.claude/himmel/install-profile.json" p
run_assert core 0
has "ancestor: a new dir holding a recorded file is recorded" 'CHECK ledger ledger PASS no-unrecorded-write '
inv B d "$H/.claude/stray-dir"
run_assert core 0
has "ancestor neg: a new dir with no recorded path under it is unrecorded" 'CHECK ledger ledger FAIL no-unrecorded-write — 1 path'

fresh
inv A f "$H/proj/.git/info/exclude" a; inv B f "$H/proj/.git/info/exclude" b
run_assert core 0
has "exclude: the project's changed info/exclude is not an unrecorded write" 'CHECK ledger ledger PASS no-unrecorded-write '
inv B f "$H/proj/.git/info/stray" s
run_assert core 0
has "exclude neg: another unrecorded file beside it still fails" 'CHECK ledger ledger FAIL no-unrecorded-write — 1 path'

fresh
printf '17 3 * * * /bin/true # seed\n' >"$LB/seed-state/crontab.txt"; cp "$LB/seed-state/crontab.txt" "$FAKE_CRON"
cp "$LB/seed-state/crontab.txt" "$LB/crontab-B.txt"
run_assert all 0
has "all: no cadence line armed at B is a precondition failure" 'CHECK precondition precondition FAIL cadence-crontab-armed-at-B '
printf '5 * * * * /x/pipeline.sh # HIMMEL-Pipeline-Harvest\n' >>"$LB/crontab-B.txt"
run_assert all 0
has "all: a partly armed crontab (pipeline only) fails naming the missing cadences" 'CHECK precondition precondition FAIL cadence-crontab-armed-at-B — no armed line for: Qmd GraphMap'
printf '5 * * * * /x/qmd.sh # HIMMEL-Qmd-Reindex\n5 * * * * /x/gm.sh # HIMMEL-GraphMapAst-Luna\n' >>"$LB/crontab-B.txt"
run_assert all 0
has "all: every cadence armed at B passes the precondition" 'CHECK precondition precondition PASS cadence-crontab-armed-at-B '
run_assert core 0
hasnt "plain profile: no armed-at-B check" 'cadence-crontab-armed-at-B'

fresh
run_assert core 0
has "no probe file (plain variant): precondition SKIP, not judged" 'CHECK precondition precondition SKIP statusline-silent-after-clone-gone '
hasnt "no probe file: never itself a PASS/FAIL" 'CHECK semantic too-much (PASS|FAIL) statusline-silent-after-clone-gone'

fresh
printf 'RC=0\n' >"$LB/statusline-probe.txt"
run_assert core 0
has "silent (rc=0, no output): PASSes" 'CHECK semantic too-much PASS statusline-silent-after-clone-gone — ok'

fresh
printf 'RC=1\nnode:internal/modules/cjs/loader:1215\n  throw err;\n  ^\n\nError: Cannot find module\n' >"$LB/statusline-probe.txt"
run_assert core 0
has "stack trace after clone-gone: FAILs, rc and a body snippet reported" 'CHECK semantic too-much FAIL statusline-silent-after-clone-gone — rc=1 output=node:internal'

fresh
printf 'RC=0\nsome unexpected output\n' >"$LB/statusline-probe.txt"
run_assert core 0
has "rc=0 but non-empty output: still FAILs (not silent)" 'CHECK semantic too-much FAIL statusline-silent-after-clone-gone — rc=0 output=some unexpected output'

QF="$H/.himmel/qmd-fork" QG="$H/.bun/install/global/node_modules/@tobilu/qmd"

fresh
inv B d "$QF"; inv C d "$QF"
run_assert core 1 1
has "--with-qmd, --purge-state: a leftover qmd-fork with no uninstall log FAILs as residue" 'CHECK residue too-little FAIL left:~/\.himmel/qmd-fork '

fresh
inv B d "$QF"
run_assert core 1 1
hasnt "--with-qmd, --purge-state: a removed qmd-fork is not flagged" 'CHECK residue too-little FAIL left:~/\.himmel/qmd-fork '

fresh
inv B d "$QF"; inv C d "$QF"
run_assert core 0 1
hasnt "--with-qmd, plain uninstall: a kept qmd-fork is not flagged" 'CHECK residue too-little FAIL left:~/\.himmel/qmd-fork '

fresh
inv B l "$QG"; inv C l "$QG"
run_assert core 0 1
hasnt "--with-qmd, plain uninstall: the bun global symlink is not flagged" 'CHECK residue too-little FAIL left:~/\.bun/install/global '
fresh
inv B l "$QG"; inv C l "$QG"
run_assert core 1 1
has "--with-qmd, --purge-state: a leftover bun global symlink with no uninstall log FAILs" 'CHECK residue too-little FAIL left:~/\.bun/install/global '

LEFT_FORK='CHECK residue too-little FAIL left:~/\.himmel/qmd-fork '
LEFT_LINK='CHECK residue too-little FAIL left:~/\.bun/install/global '
NAMED_FORK="  kept: $QF (not confirmed). To remove the search tool yourself, delete this folder."
NAMED_LINK="  kept: $QG (the qmd global symlink into the checkout, which was not removed)"
kept_world() {
    fresh
    both "B C" d "$QF"; both "B C" f "$QF/dist/cli/qmd.js"; both "B C" l "$QG" x "$1"
    shift
    printf '%s\n' "$@" >"$LB/uninstall.log"
    run_assert core 1 1
}
for target in "$QF" "$QF/"; do
    kept_world "$target" "$NAMED_FORK" "$NAMED_LINK"
    has "--with-qmd, --purge-state: a named qmd-fork and its named symlink to ${target#"$H/"} pass" 'CHECK residue too-little PASS left '
done
parents_world() {
    fresh
    both "B C" d "$QF"; both "B C" l "$QG" x "$QF"
    local p="$QG"
    while [ "${p%/*}" != "$H" ]; do p="${p%/*}"; both "B C" d "$p"; done
    [ -z "${1:-}" ] || both "B C" f "$1" left
    printf '%s\n' "$NAMED_FORK" "$NAMED_LINK" >"$LB/uninstall.log"
    run_assert core 1 1
}
parents_world
has "--with-qmd, --purge-state: the parent folders of a named kept symlink pass" 'CHECK residue too-little PASS left '
has "--with-qmd, --purge-state: a parent folder written at install with no ledger row is still named" 'PATH ledger no-unrecorded-write ~/\.bun/install/global$'
parents_world "${QG%/*}/leftover"
has "--with-qmd, --purge-state: a file left beside the kept symlink FAILs" "$LEFT_LINK"
has "--with-qmd, --purge-state: the file left beside the kept symlink is named" 'PATH residue left ~/\.bun/install/global/node_modules/@tobilu/leftover$'
has "--with-qmd, --purge-state: the folder that holds it is named" 'PATH residue left ~/\.bun/install/global/node_modules/@tobilu$'
kept_world "$QF" "  kept: $QF/.himmel-build-ok (already-absent)" "$NAMED_LINK"
has "--with-qmd, --purge-state: a kept qmd-fork the uninstall did not name FAILs" "$LEFT_FORK"
has "--with-qmd, --purge-state: the symlink into a qmd-fork the uninstall did not name FAILs" "$LEFT_LINK"
kept_world "$QF" "$NAMED_FORK"
hasnt "--with-qmd, --purge-state: a named qmd-fork passes without its symlink" "$LEFT_FORK"
has "--with-qmd, --purge-state: a symlink the uninstall did not name FAILs" "$LEFT_LINK"
for target in "$H/elsewhere" "$QF/../elsewhere" "$QF-other"; do
    kept_world "$target" "$NAMED_FORK" "$NAMED_LINK"
    has "--with-qmd, --purge-state: a named symlink that points to ${target#"$H/"} FAILs" "$LEFT_LINK"
done

fresh
inv B d "$QF"; inv C d "$QF"
run_assert core 0
has "no --with-qmd: a leftover qmd-fork still FAILs generically" 'CHECK residue too-little FAIL left:~/\.himmel/qmd-fork '

fresh
printf '%s\n' "$H/.cache/qmd/user-data.txt" >>"$LB/seeded.list"
both "A B C" f "$H/.cache/qmd/user-data.txt" "user qmd data"
run_assert core 0 1
has "pre-existing qmd data unchanged: PASSes byte-identical" 'CHECK identity identity PASS seeded:~/\.cache/qmd/user-data\.txt '

fresh
printf '%s\n' "$H/.cache/qmd/user-data.txt" >>"$LB/seeded.list"
both "A B" f "$H/.cache/qmd/user-data.txt" "user qmd data"
inv C f "$H/.cache/qmd/user-data.txt" mutated
run_assert core 0 1
has "pre-existing qmd data mutated: FAILs" 'CHECK identity identity FAIL seeded:~/\.cache/qmd/user-data\.txt '

seed() {
    OUT=$(HOME="$H" PATH="$FAKEBIN:$PATH" GIT_TEMPLATE_DIR=/nonexistent-git-template HIMMEL_RT_GUEST=1 RT_PROFILE="$1" bash "$LB/seed-provenance.sh" 2>&1); RC=$?
}
fresh; rm -rf "$H"; mkdir -p "$H"
seed all
if [ "$RC" -eq 0 ]; then pass "seed (all) succeeds"; else fail_case "seed (all) succeeds (rc=$RC)"; printf '%s\n' "$OUT" | sed 's/^/    /'; fi
for b in qmd graphify; do
    if [ -x "$H/.local/bin/$b" ]; then pass "seed (all): $b stub is executable"; else fail_case "seed (all): $b stub is executable"; fi
    if grep -qxF "$H/.local/bin/$b" "$LB/seeded.list"; then pass "seed (all): $b stub is in seeded.list"; else fail_case "seed (all): $b stub is in seeded.list"; fi
done
for f in .claude/channels/telegram/.env .claude/channels/telegram/access.json .claude/handover/bridge/state.json; do
    if [ -s "$H/$f" ]; then pass "seed: $f exists"; else fail_case "seed: $f exists"; fi
    if grep -qxF "$H/$f" "$LB/state.list"; then pass "seed: $f is in state.list"; else fail_case "seed: $f is in state.list"; fi
    if grep -qxF "$H/$f" "$LB/seeded.list"; then fail_case "seed: $f is NOT in seeded.list (purge removes it)"; else pass "seed: $f is not in seeded.list"; fi
done
for d in .claude/channels/telegram .claude/handover/bridge; do
    if grep -qxF "$H/$d" "$LB/state.list"; then pass "seed: $d dir is in state.list"; else fail_case "seed: $d dir is in state.list"; fi
done
if jq -e . "$H/.claude/channels/telegram/access.json" "$H/.claude/handover/bridge/state.json" >/dev/null 2>&1; then pass "seed: the JSON state files parse"; else fail_case "seed: the JSON state files parse"; fi

fresh; rm -rf "$H"; mkdir -p "$H"
seed core
if [ -e "$H/.local/bin/qmd" ] || [ -e "$H/.local/bin/graphify" ]; then fail_case "seed (core): no qmd/graphify stubs"; else pass "seed (core): no qmd/graphify stubs"; fi
if [ -s "$H/.claude/channels/telegram/.env" ]; then pass "seed (core): state is seeded under every profile"; else fail_case "seed (core): state is seeded under every profile"; fi

for t in .claude/channels/telegram/.env .claude/handover/bridge/state.json .claude/channels/telegram/access.json; do
    fresh; rm -rf "$H"; mkdir -p "$H/$(dirname "$t")"; echo mine >"$H/$t"
    seed core
    if [ "$RC" -eq 2 ] && grep -q "refusing: $H/$t already exists" <<<"$OUT"; then pass "seed refuses an existing $t"; else fail_case "seed refuses an existing $t (rc=$RC)"; fi
done
for d in .claude/channels/telegram .claude/handover/bridge; do
    fresh; rm -rf "$H"; mkdir -p "$H/$d"
    seed core
    if [ "$RC" -eq 2 ] && grep -q "refusing: $H/$d already exists" <<<"$OUT"; then pass "seed refuses an existing $d dir"; else fail_case "seed refuses an existing $d dir (rc=$RC)"; fi
done
fresh; rm -rf "$H"; mkdir -p "$H/.local/bin"; echo mine >"$H/.local/bin/qmd"
seed all
if [ "$RC" -eq 2 ] && grep -q "refusing: $H/.local/bin/qmd already exists" <<<"$OUT"; then pass "seed (all) refuses an existing qmd"; else fail_case "seed (all) refuses an existing qmd (rc=$RC)"; fi
fresh; rm -rf "$H"; mkdir -p "$H/.local/bin"; echo mine >"$H/.local/bin/qmd"
seed core
if [ "$RC" -eq 0 ]; then pass "seed (core) leaves an existing qmd alone"; else fail_case "seed (core) leaves an existing qmd alone (rc=$RC)"; fi

fresh
FAKE_SYSTEMD_MANAGER_RC=1 run_assert core 0
has "no systemd --user manager: unit:mine.service is SKIPped" 'CHECK parse too-much SKIP unit:mine\.service — no systemd --user manager'
fresh
FAKE_SYSTEMD_MANAGER_RC=0 FAKE_SYSTEMD_ANALYZE_RC=1 run_assert core 0
has "manager reachable + a failing verify: unit:mine.service still FAILs" 'CHECK parse too-much FAIL unit:mine\.service —'
fresh
FAKE_SYSTEMD_MANAGER_RC=0 FAKE_SYSTEMD_ANALYZE_RC=0 run_assert core 0
has "manager reachable + a passing verify: unit:mine.service PASSes" 'CHECK parse too-much PASS unit:mine\.service —'

snap_world() {
    fresh
    local P1="$H/proj/scripts/w.sh" P2="$H/.claude/plugins/claude-hud/config.json"
    local S1="$H/.himmel/provenance-backups/I1/001-w.sh.ours" S2="$H/.himmel/provenance-backups/I1/002-config.json.ours"
    local s1json="\"$S1\""
    [ "$1" != null ] || s1json='null,"snap_skip":"too-large"'
    if [ "$1" = norows ]; then
        printf '%s\n' '{"op":"install-begin"}' '{"op":"install-end","status":"ok"}' >"$LB/ledger-B.jsonl"
        return
    fi
    printf '%s\n' '{"op":"install-begin"}' \
        "{\"kind\":\"file\",\"op\":\"create\",\"class\":\"code\",\"manifest_row\":\"adopter-scripts\",\"path\":\"$P1\",\"snap\":\"$H/stale\"}" \
        "{\"kind\":\"file\",\"op\":\"replace\",\"class\":\"code\",\"manifest_row\":\"adopter-scripts\",\"path\":\"$P1\",\"snap\":$s1json}" \
        "{\"kind\":\"file\",\"op\":\"replace\",\"class\":\"code\",\"manifest_row\":\"hud-config\",\"path\":\"$P2\",\"snap\":\"$S2\"}" \
        "{\"kind\":\"tree\",\"op\":\"replace\",\"class\":\"state\",\"manifest_row\":\"hud-config\",\"path\":\"$H/.claude/plugins/claude-hud\"}" \
        '{"op":"install-end","status":"ok"}' >"$LB/ledger-B.jsonl"
    inv B f "$P1" ours1; inv B f "$P2" ours2
    [ "$1" = missing ] || inv B f "$S1" ours1
    [ "$1" = differs ] && { drop B "$S1"; inv B f "$S1" not-ours1; }
    inv B f "$S2" ours2
    return 0
}
snap_world ok; run_assert core 0
has "snap ok: adopter-scripts snapshots equal the installed bytes (last row wins)" 'CHECK ledger ledger PASS ledger-snap-adopter-scripts '
has "snap ok: hud-config snapshot equals the installed bytes" 'CHECK ledger ledger PASS ledger-snap-hud-config '
snap_world null; run_assert core 0
has "snap null: a too-large skip on adopter-scripts FAILs and names why" 'CHECK ledger ledger FAIL ledger-snap-adopter-scripts — .*snap too-large'
has "snap null: hud-config is judged on its own" 'CHECK ledger ledger PASS ledger-snap-hud-config '
snap_world missing; run_assert core 0
has "snap file absent at B FAILs" 'CHECK ledger ledger FAIL ledger-snap-adopter-scripts — .*no snapshot file at B'
snap_world differs; run_assert core 0
has "snap bytes differing from the installed file FAILs" 'CHECK ledger ledger FAIL ledger-snap-adopter-scripts — .*snapshot differs'
snap_world norows; run_assert core 0
has "no class=code rows: SKIP, never a vacuous PASS" 'CHECK precondition precondition SKIP ledger-snap-adopter-scripts '
hasnt "no class=code rows: nothing passes" 'CHECK ledger ledger PASS ledger-snap-'

block_world() {
    fresh
    local P1="$H/.claude/CLAUDE.md" P2="$H/.codex/AGENTS.md"
    local S1="$H/.himmel/provenance-backups/I1/001-CLAUDE.md.ours" S2="$H/.himmel/provenance-backups/I1/002-AGENTS.md.ours"
    local s1json="\"$S1\"" sh1 sh2
    sh1=$(sha blk1); sh2=$(sha blk2)
    [ "$1" != null ] || s1json='null,"snap_skip":"too-large"'
    printf '%s\n' '{"op":"install-begin"}' \
        "{\"kind\":\"block\",\"op\":\"insert\",\"class\":\"code\",\"manifest_row\":\"user-claude-md\",\"path\":\"$P1\",\"snap\":$s1json,\"post\":{\"sha\":\"$sh1\"}}" \
        "{\"kind\":\"block\",\"op\":\"insert\",\"class\":\"code\",\"manifest_row\":\"user-agents-md\",\"path\":\"$P2\",\"snap\":\"$S2\",\"post\":{\"sha\":\"$sh2\"}}" \
        '{"op":"install-end","status":"ok"}' >"$LB/ledger-B.jsonl"
    inv B f "$P1" file1; inv B f "$P2" file2
    [ "$1" = missing ] || inv B f "$S1" blk1
    [ "$1" = differs ] && { drop B "$S1"; inv B f "$S1" not-blk1; }
    inv B f "$S2" blk2
    return 0
}
block_world ok; run_assert core 0
has "block snap ok: CLAUDE.md snapshot equals the recorded block" 'CHECK ledger ledger PASS ledger-snap-user-claude-md '
has "block snap ok: AGENTS.md snapshot equals the recorded block" 'CHECK ledger ledger PASS ledger-snap-user-agents-md '
block_world null; run_assert core 0
has "block snap null: a too-large skip FAILs and names why" 'CHECK ledger ledger FAIL ledger-snap-user-claude-md — .*snap too-large'
has "block snap null: the other file is judged on its own" 'CHECK ledger ledger PASS ledger-snap-user-agents-md '
block_world missing; run_assert core 0
has "block snap file absent at B FAILs" 'CHECK ledger ledger FAIL ledger-snap-user-claude-md — .*no snapshot file at B'
block_world differs; run_assert core 0
has "block snap bytes differing from the recorded sha FAILs" 'CHECK ledger ledger FAIL ledger-snap-user-claude-md — .*snapshot differs from the recorded block'
snap_world norows; run_assert core 0
has "no block rows: SKIP, never a vacuous PASS" 'CHECK precondition precondition SKIP ledger-snap-user-claude-md '

UPD="$H/.himmel/logs" ULOG="$H/.himmel/logs/himmel-update-20261219-120000.log"
upd_world() { fresh; inv C d "$UPD"; inv C f "$ULOG" lg; inv C f "$UPD/himmel-update-latest.log" lg; }
upd_world
RT_UPDATE=1 run_assert core 0
hasnt "row a: plain, RT_UPDATE=1: the exact update logs are not residue" 'CHECK residue [a-z-]+ FAIL [a-z]+:~/\.himmel/logs'
upd_world
run_assert core 0
has "row b: plain, no RT_UPDATE: the update logs are residue" 'CHECK residue too-little FAIL left:~/\.himmel/logs'
upd_world
RT_UPDATE=1 run_assert core 1
has "row c: purge, RT_UPDATE=1: the update logs are still residue" 'CHECK residue too-little FAIL left:~/\.himmel/logs'
fresh; inv C d "$UPD"; inv C f "$UPD/other.txt" x
RT_UPDATE=1 run_assert core 0
has "row d: RT_UPDATE=1 does not allow another file under ~/.himmel/logs" 'CHECK residue too-little FAIL left:~/\.himmel/logs/other\.txt'

CHURN="$WORK/churn.txt"
sys_world() {
    fresh
    local l
    for l in A C; do
        printf 'd\t755\t4096\t/usr/local\t\n' >"$INV/inv-$l/sys.meta"
        printf '%s  /etc/hosts\n' "$(sha hosts)" >"$INV/inv-$l/etc.sha"
        printf '## dpkg\nrtk 1.3.0\nfoo 1.0\n## global node_modules\ncorepack\n## user crontab\n\n## PATH lookups\nclaude -> /usr/local/bin/claude\n' >"$INV/inv-$l/pkgs.txt"
    done
    printf '# churn list\n' >"$CHURN"
}
sys_run() { RT_SYS=1 RT_SYS_CHURN_FILE="$CHURN" run_assert core 0; }
sys_world; sys_run
has "sys: no difference A to C prints one PASS" 'CHECK system [a-z-]+ PASS system '
hasnt "sys: no difference prints no FAIL" 'CHECK system [a-z-]+ FAIL'
sys_world; printf 'f\t755\t10\t/usr/local/bin/x\t\n' >>"$INV/inv-C/sys.meta"
sys_run
has "row e: a new /usr/local/bin/x fails" 'CHECK system too-little FAIL sys:/usr/local/bin/x '
sys_world; printf 'f\t755\t10\t/usr/local/bin/x\t\n' >>"$INV/inv-C/sys.meta"
printf '/usr/local/bin/x # a comment\n' >"$CHURN"; sys_run
hasnt "row f: an exact path in the churn file passes" 'CHECK system [a-z-]+ FAIL'
sys_world; printf 'f\t644\t1\t/var/lib/systemd/linger/u\t\n' >>"$INV/inv-C/sys.meta"
printf '/var/lib/systemd/linger/\n' >"$CHURN"; sys_run
hasnt "row f: a /-ended prefix passes a path beneath it" 'CHECK system [a-z-]+ FAIL'
sys_world; sed -i 's/^foo 1.0$/foo 2.0/' "$INV/inv-C/pkgs.txt"  # gnu-ok: linux-only suite (uname guard at the top)
sys_run
has "row f: a changed foo line fails without a pkg entry" 'CHECK system too-little FAIL sys:foo '
printf 'pkg:foo\n' >"$CHURN"; sys_run
hasnt "row f: pkg:foo passes a changed foo line" 'CHECK system [a-z-]+ FAIL'
sys_world; RT_SYS=1 RT_SYS_CHURN_FILE="$WORK/none.txt" run_assert core 0
if [ "$RC" -eq 2 ]; then pass "row g: a missing churn file is rc 2"; else fail_case "row g: a missing churn file is rc 2 (rc=$RC)"; fi
sys_world; RT_SYS=1 run_assert core 0
if [ "$RC" -eq 2 ]; then pass "row g: no churn file variable is rc 2"; else fail_case "row g: no churn file variable is rc 2 (rc=$RC)"; fi
sys_world; sed -i 's/^rtk 1.3.0$/rtk 1.4.0/' "$INV/inv-C/pkgs.txt"  # gnu-ok: linux-only suite (uname guard at the top)
RT_SYS_UPDATER_PKGS=rtk sys_run
hasnt "row h: RT_SYS_UPDATER_PKGS=rtk skips the rtk dpkg line" 'CHECK system [a-z-]+ FAIL'
sys_run
has "row h: without RT_SYS_UPDATER_PKGS the rtk change fails" 'CHECK system too-little FAIL sys:rtk '
sys_world; printf 'zzz 1\n' >>"$INV/inv-C/pkgs.txt"; sed -i 's/^## user crontab$/## user crontab\nx/' "$INV/inv-C/pkgs.txt"  # gnu-ok: linux-only suite (uname guard at the top)
sys_run
hasnt "sys: a user crontab section change is not compared" 'CHECK system [a-z-]+ FAIL sys:x'
sys_world; printf '%s  /etc/hosts\n' "$(sha hosts2)" >"$INV/inv-C/etc.sha"
sys_run
has "sys: a changed /etc file fails" 'CHECK system too-little FAIL sys:/etc/hosts '
both_world() {
    sys_world
    local l; for l in A C; do printf 'f\t644\t5\t/etc/hosts\t\n' >>"$INV/inv-$l/sys.meta"; done
}
both_world; printf '%s  /etc/hosts\n' "$(sha hosts2)" >"$INV/inv-C/etc.sha"
sys_run
has "sys: a path in both sys.meta and etc.sha, only its sha changed, fails" 'CHECK system too-little FAIL sys:/etc/hosts '
both_world; sed -i 's/^f\t644\t/f\t600\t/' "$INV/inv-C/sys.meta"  # gnu-ok: linux-only suite (uname guard at the top)
sys_run
has "sys: a path in both sys.meta and etc.sha, only its mode changed, fails" 'CHECK system too-little FAIL sys:/etc/hosts '
both_world; printf '%s  /etc/hosts\n' "$(sha hosts2)" >"$INV/inv-C/etc.sha"
printf '/etc/hosts\n' >"$CHURN"; sys_run
hasnt "sys: a churn path covers both its sha and meta rows" 'CHECK system [a-z-]+ FAIL'
sys_world; sed -i '/corepack/d' "$INV/inv-C/pkgs.txt"  # gnu-ok: linux-only suite (uname guard at the top)
sys_run
has "sys: a global node_modules entry gone at C fails too-much" 'CHECK system too-much FAIL sys:corepack '
sys_world; printf 'claude -> /usr/bin/claude\n' >>"$INV/inv-C/pkgs.txt"
sys_run
has "sys: a new PATH lookup fails" 'CHECK system too-little FAIL sys:claude -> /usr/bin/claude '
sys_world; rm -f "$INV/inv-C/etc.sha"; sys_run
if [ "$RC" -eq 2 ]; then pass "sys: a missing etc.sha is rc 2"; else fail_case "sys: a missing etc.sha is rc 2 (rc=$RC)"; fi
sys_world; : >"$INV/inv-C/sys.meta"; : >"$INV/inv-C/etc.sha"; : >"$INV/inv-C/pkgs.txt"; sys_run
if [ "$RC" -eq 2 ]; then pass "sys: an empty system inventory is rc 2"; else fail_case "sys: an empty system inventory is rc 2 (rc=$RC)"; fi
fresh; run_assert core 0
hasnt "sys: no system group without RT_SYS" 'CHECK system '

CFG="$H/.himmel/config.json"
cfg_world() { fresh; printf '%s\n' "$CFG" >>"$LB/seeded.list"; both "A B" f "$CFG" cfg; }
cfg_world
run_assert core 1
has "row i: purge, config.json gone: state-purged PASS" 'CHECK state too-little PASS state-purged:\.himmel/config\.json '
has "row i: purge, config.json gone: the user-value check passes" 'CHECK semantic too-much PASS himmel-config-user-value — not compared'
hasnt "row i: purge, config.json gone: no seeded line" 'seeded:~/\.himmel/config\.json'
cfg_world; both C f "$CFG" cfg
run_assert core 1
has "row j: purge, config.json still present: state-purged FAIL" 'CHECK state too-little FAIL state-purged:\.himmel/config\.json '
cfg_world
run_assert core 0
has "row k: plain, config.json gone: seeded FAIL as now" 'CHECK identity too-much FAIL seeded:~/\.himmel/config\.json '
has "row k: plain, config.json gone: the user-value check fails as now" 'CHECK semantic too-much FAIL himmel-config-user-value '
hasnt "row k: plain: no state-purged line" 'state-purged:\.himmel/config'

echo
if [ "$FAILED" -eq 0 ]; then echo "test-assert-provenance: all passed"; exit 0; fi
echo "test-assert-provenance: $FAILED FAILED"
exit 1
