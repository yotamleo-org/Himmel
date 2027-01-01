#!/usr/bin/env bash
# Platform guard: bash + jq only.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fails=0
passes=0
check() {
    if [ "$2" = "$3" ]; then passes=$((passes + 1)); echo "ok - $1"
    else fails=$((fails + 1)); echo "FAIL - $1: [$2] != [$3]"; fi
}
fmode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }  # gnu-ok: BSD stat -f paired

td=$(mktemp -d "${TMPDIR:-/tmp}/prov-read-test.XXXXXX") || { echo "FAIL: mktemp" >&2; exit 1; }
trap '[ -n "${td:-}" ] && [ -d "$td" ] && rm -rf "$td"' EXIT
td=$(cd -P "$td" && pwd -P) || { echo "FAIL: resolve td" >&2; exit 1; }
export HOME="$td/home"
mkdir -p "$HOME"
export HIMMEL_PROVENANCE_DIR="$td/prov"
export HIMMEL_PROVENANCE_NOW=2026-09-21T00:00:00Z
unset HIMMEL_PROVENANCE_IID DRY_RUN CLAUDE_CONFIG_DIR
w="$td/cwd"
mkdir -p "$w"
cd "$w" || exit 1

# shellcheck source=scripts/lib/provenance.sh
. "$here/provenance.sh"
# shellcheck source=scripts/lib/provenance-read.sh
. "$here/provenance-read.sh"
# shellcheck source=scripts/lib/provenance-identity.sh
. "$here/provenance-identity.sh"

ledger="$HIMMEL_PROVENANCE_DIR/provenance.jsonl"
reset() { unset HIMMEL_PROVENANCE_IID _PROV_OWNS; rm -rf "$HIMMEL_PROVENANCE_DIR"; }
u_for() {
    prov_read_units "$@" | head -n1
}
field() { printf '%s' "$1" | jq -r "$2"; }

reset
prov_read_load
check "missing ledger -> state" "$PROV_READ_STATE" "missing"
check "missing ledger -> rows" "$PROV_READ_ROWS" "0"
prov_read_cleanup

reset
mkdir -p "$HIMMEL_PROVENANCE_DIR"
printf 'keep\n' > "$w/victim.jsonl"
ln -s "$w/victim.jsonl" "$ledger"
prov_read_load
check "symlinked ledger -> unparsable" "$PROV_READ_STATE" "unparsable"
prov_read_cleanup

reset
prov_begin --iid S1 --writer t
{
    printf 'not json at all\n'
    printf '{}\n'
    printf '{"op":5}\n'
} >> "$ledger"
prov_end ok
prov_read_load
check "garbage lines: state stays ok" "$PROV_READ_STATE" "ok"
check "garbage lines: counted as bad" "$PROV_READ_BAD_ROWS" "3"
check "garbage lines: valid rows unaffected" "$PROV_READ_ROWS" "2"
prov_read_cleanup

reset
mkdir -p "$HIMMEL_PROVENANCE_DIR"
{
    printf '%s\n' '{"t":"2026-09-21T00:00:00Z","iid":"X1","op":"create","kind":"file","path":"/x"}'
} > "$ledger"
prov_read_load
check "first row not install-begin -> unparsable" "$PROV_READ_STATE" "unparsable"
prov_read_cleanup

reset
mkdir -p "$HIMMEL_PROVENANCE_DIR"
{
    printf '%s\n' '{"t":"2026-09-21T00:00:00Z","iid":"F1","op":"install-begin","home":"/some/other/home"}'
    printf '%s\n' '{"t":"2026-09-21T00:00:00Z","iid":"F1","op":"install-end","status":"ok","failed_step":null}'
} > "$ledger"
prov_read_load
check "foreign home -> state" "$PROV_READ_STATE" "foreign"
check "foreign home names both homes" "$(printf '%s' "$PROV_READ_REASON" | grep -c "/some/other/home")" "1"
prov_read_cleanup

reset
prov_begin --iid P1 --writer t
prov_record create file "$w/p.txt" --post-file "$here/provenance.sh"
prov_read_load
check "partial: state stays ok" "$PROV_READ_STATE" "ok"
check "partial: flag set" "$PROV_READ_PARTIAL" "1"
prov_read_cleanup
unset HIMMEL_PROVENANCE_IID _PROV_OWNS

reset
prov_begin --iid C1 --writer t
printf 'v1\n' > "$w/f.txt"
prov_record create file "$w/f.txt" --pre-absent --post-file "$w/f.txt" --scope user --class code
snap1=$(mktemp "$td/snap1.XXXXXX") || exit 1; cp "$w/f.txt" "$snap1"
printf 'v2\n' > "$w/f.txt"
prov_record replace file "$w/f.txt" --pre-file "$snap1" --backup --post-file "$w/f.txt" --scope user --class code
prov_record noop file "$w/f.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/f.txt")
check "chain: governed" "$(field "$u" .governed)" "true"
check "chain: eff_pre is absent (the create's pre, since presha(replace)==create's post.sha)" "$(field "$u" '.eff_pre.state')" "absent"
check "chain: eff_post is the replace's post" "$(field "$u" '.eff_post.sha')" "$(prov_sha_file "$w/f.txt")"
check "chain: ops includes noop but does not reorder eff_pre/post" "$(field "$u" '.ops|join(",")')" "create,replace,noop"
prov_read_cleanup
rm -f "$snap1"

reset
prov_begin --iid R1 --writer t
printf 'orig\n' > "$w/r.txt"; chmod 640 "$w/r.txt"
snap2=$(mktemp "$td/snap2.XXXXXX") || exit 1; cp -p "$w/r.txt" "$snap2"
printf 'newer\n' > "$w/r.txt"; chmod 644 "$w/r.txt"
prov_record replace file "$w/r.txt" --pre-file "$snap2" --backup --post-file "$w/r.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/r.txt")
check "replace+backup: verdict" "$(prov_read_verdict "$u")" "restore ours"
prov_read_apply "$u" restore
check "restore: bytes back to pre" "$(cat "$w/r.txt")" "orig"
check "restore: mode back to pre (0640)" "$(fmode "$w/r.txt")" "640"
check "restore: sha verified" "$(prov_sha_file "$w/r.txt")" "$(field "$u" '.eff_pre.sha')"
prov_read_cleanup
rm -f "$snap2"

reset
prov_begin --iid M1 --writer t
printf 'installed\n' > "$w/m.txt"
prov_record create file "$w/m.txt" --pre-absent --post-file "$w/m.txt" --scope user --class code
prov_end ok
printf 'user changed this\n' > "$w/m.txt"
prov_read_load
u=$(u_for --path "$w/m.txt")
check "user-modified verdict" "$(prov_read_verdict "$u")" "keep user-modified"
prov_read_cleanup

reset
prov_begin --iid A1 --writer t
printf 'gone\n' > "$w/abs.txt"
prov_record create file "$w/abs.txt" --pre-absent --post-file "$w/abs.txt" --scope user --class code
prov_end ok
rm -f "$w/abs.txt"
prov_read_load
u=$(u_for --path "$w/abs.txt")
check "already-absent verdict" "$(prov_read_verdict "$u")" "keep already-absent"
prov_read_cleanup

reset
prov_begin --iid AB1 --writer t
printf 'orig\n' > "$w/ab.txt"
snapAB=$(mktemp "$td/snapAB.XXXXXX") || exit 1; cp "$w/ab.txt" "$snapAB"
printf 'newer\n' > "$w/ab.txt"
prov_record replace file "$w/ab.txt" --pre-file "$snapAB" --backup --post-file "$w/ab.txt" --scope user --class code
prov_end ok
printf 'orig\n' > "$w/ab.txt"
prov_read_load
u=$(u_for --path "$w/ab.txt")
check "L==B verdict: keep already-base" "$(prov_read_verdict "$u")" "keep already-base"
check "L==B: unit is resolved (backup releasable)" "$(prov_read_unit_resolved "$u" "" && echo yes || echo no)" "yes"
prov_read_cleanup
rm -f "$snapAB"

reset
prov_begin --iid UM1 --writer t
printf 'orig\n' > "$w/um.txt"
snapUM=$(mktemp "$td/snapUM.XXXXXX") || exit 1; cp "$w/um.txt" "$snapUM"
printf 'newer\n' > "$w/um.txt"
prov_record replace file "$w/um.txt" --pre-file "$snapUM" --backup --post-file "$w/um.txt" --scope user --class code
prov_end ok
printf 'something else entirely\n' > "$w/um.txt"
prov_read_load
u=$(u_for --path "$w/um.txt")
check "keep user-modified verdict (control)" "$(prov_read_verdict "$u")" "keep user-modified"
check "keep user-modified: unit NOT resolved (backup held)" "$(prov_read_unit_resolved "$u" "" && echo yes || echo no)" "no"
prov_read_cleanup
rm -f "$snapUM"

reset
CE1="$w/cenv1.json"
printf '{}\n' > "$CE1"
prov_begin --iid CV1 --writer t
prov_record create json-key "$CE1" --unit /env --post-json '{}' --scope user --class code
prov_record create json-key "$CE1" --unit /env/HANDOVER_DIR --pre-absent --post-json '"/h/one"' --scope user --class code
prov_end ok
printf '%s' '{"env":{"USER_ADDED":"x"}}' > "$CE1"
prov_read_load
ucontainer1=$(prov_read_units --path "$CE1" --kind json-key | jq -c 'select(.unit=="/env")')
check "container-children: all governed children clean -> surgical container-children" \
    "$(prov_read_verdict "$ucontainer1")" "surgical container-children"
prov_read_cleanup

reset
CE1B="$w/cenv1b.json"
printf '{}\n' > "$CE1B"
prov_begin --iid CV1B --writer t
prov_record create json-key "$CE1B" --unit /env --post-json '{}' --scope user --class code
prov_record create json-key "$CE1B" --unit /env/HANDOVER_DIR --pre-absent --post-json '"/h/one"' --scope user --class code
prov_end ok
printf '%s' '{"env":{"HANDOVER_DIR":"/h/one","USER_ADDED":"x"}}' > "$CE1B"
prov_read_load
ucontainer1b=$(prov_read_units --path "$CE1B" --kind json-key | jq -c 'select(.unit=="/env")')
check "container-children codex-1: a still-live (never-reverted) child is NOT clean -> keep user-modified" \
    "$(prov_read_verdict "$ucontainer1b")" "keep user-modified"
prov_read_cleanup

reset
CE2="$w/cenv2.json"
printf '{}\n' > "$CE2"
prov_begin --iid CV2 --writer t
prov_record create json-key "$CE2" --unit /env --post-json '{}' --scope user --class code
prov_record create json-key "$CE2" --unit /env/HANDOVER_DIR --pre-absent --post-json '"/h/one"' --scope user --class code
prov_end ok
printf '%s' '{"env":{"HANDOVER_DIR":"/h/user-changed"}}' > "$CE2"
prov_read_load
ucontainer2=$(prov_read_units --path "$CE2" --kind json-key | jq -c 'select(.unit=="/env")')
check "container-children control: a kept child makes the container kept too" \
    "$(prov_read_verdict "$ucontainer2")" "keep user-modified"
prov_read_cleanup

reset
prov_begin --iid N1 --writer t
prov_record noop file "$w/pre.txt" --field preexisted=true --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/pre.txt")
check "noop-only + preexisted: ungoverned" "$(field "$u" .governed)" "false"
check "noop-only + preexisted: verdict" "$(prov_read_verdict "$u")" "keep noop-preexisted"
prov_read_cleanup

reset
prov_begin --iid N2 --writer t
prov_record noop file "$w/nopre.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/nopre.txt")
check "noop-only, no preexisted flag: verdict" "$(prov_read_verdict "$u")" "heuristic heuristic"
prov_read_cleanup

reset
prov_begin --iid H1 --writer t
printf 'x\n' > "$w/h.txt"
prov_record create file "$w/h.txt" --pre-absent --post-file "$w/h.txt" --scope user --class code
prov_record noop file "$w/h.txt" --field preexisted=true --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/h.txt")
check "still governed by the create" "$(field "$u" .governed)" "true"
check "verdict is remove ours, not kept" "$(prov_read_verdict "$u")" "remove ours"
prov_read_cleanup

reset
HS="$w/hsettings.json"
printf '{}\n' > "$HS"
prov_begin --iid RA1 --writer adopt.sh
prov_record create json-key "$HS" --unit /env/HANDOVER_DIR --pre-absent --post-json '"/h/one"' --scope user --class code --row user-settings
prov_end ok
printf '%s' '{"env":{"HANDOVER_DIR":"/h/one"}}' > "$HS"
prov_begin --iid RA2 --writer adopt.sh
prov_record noop json-key "$HS" --unit /env/HANDOVER_DIR --pre-json '"/h/one"' --post-json '"/h/one"' --field preexisted=true --scope user --class code --row user-settings
prov_end ok
prov_read_load
u=$(u_for --path "$HS")
check "re-adopt json-key: one unit" "$(prov_read_units --path "$HS" | wc -l | tr -d ' ')" "1"
check "re-adopt json-key: governed by the first install's create" "$(field "$u" .governed)" "true"
check "re-adopt json-key: not noop-preexisted-only" "$(field "$u" .preexisted_only)" "false"
check "re-adopt json-key: verdict is remove ours" "$(prov_read_verdict "$u")" "remove ours"
prov_read_cleanup

reset
printf '%s' '{"env":{"HANDOVER_DIR":"/h/op"}}' > "$HS"
prov_begin --iid RC1 --writer adopt.sh
prov_record noop json-key "$HS" --unit /env/HANDOVER_DIR --pre-json '"/h/op"' --post-json '"/h/op"' --field preexisted=true --scope user --class code --row user-settings
prov_end ok
prov_read_load
u=$(u_for --path "$HS")
check "control: lone noop json-key is ungoverned" "$(field "$u" .governed)" "false"
check "control: lone noop json-key verdict is keep noop-preexisted" "$(prov_read_verdict "$u")" "keep noop-preexisted"
prov_read_cleanup

reset
S1="$w/settings1.json"
printf '{}\n' > "$S1"
prov_begin --iid K1 --writer t
prov_record create json-key "$S1" --unit '/env/a~1b' --pre-absent --post-json '"v"' --scope user --class code
prov_end ok
printf '%s' '{"env":{"a/b":"v"}}' > "$S1"
prov_read_load
u=$(u_for --path "$S1")
check "json-key ~1 escaping: unit stored verbatim" "$(field "$u" .unit)" "/env/a~1b"
check "json-key ~1 escaping: current finds the literal-slash key" "$(prov_read_current "$u")" "$(prov_sha_json '"v"')"
prov_read_apply "$u" remove
check "json-key ~1 escaping: key removed" "$(jq -c . "$S1")" '{"env":{}}'
prov_read_cleanup

reset
C1="$w/claude1.json"
printf '%s' '{"projects":{"/other":{"x":1},"/p":{"hasTrustDialogAccepted":true}}}' > "$C1"
prov_begin --iid P1 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
    --field parent_created=true --scope user --class code --row workspace-trust
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove + parent_created: empty parent dropped, siblings kept" "$(jq -c . "$C1")" '{"projects":{"/other":{"x":1}}}'
prov_read_cleanup

reset
printf '%s' '{"projects":{"/p":{"hasTrustDialogAccepted":true}}}' > "$C1"
prov_begin --iid P2 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
    --field parent_created=false --scope user --class code --row workspace-trust
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove control: parent not created by install is kept" "$(jq -c . "$C1")" '{"projects":{"/p":{}}}'
prov_read_cleanup

reset
printf '%s' '{"projects":{"/p":{"hasTrustDialogAccepted":true,"allowedTools":["Bash"]}}}' > "$C1"
prov_begin --iid P3 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
    --field parent_created=true --scope user --class code --row workspace-trust
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove control: created parent holding a value the user set is kept" "$(jq -c . "$C1")" '{"projects":{"/p":{"allowedTools":["Bash"]}}}'
prov_read_cleanup

reset
printf '%s' '{"projects":{"/other":{"x":1},"/p":{"hasTrustDialogAccepted":true,"allowedTools":[],"mcpContextUris":[],"mcpServers":{},"enabledMcpjsonServers":[],"disabledMcpjsonServers":[],"projectOnboardingSeenCount":0,"hasClaudeMdExternalIncludesApproved":false,"hasClaudeMdExternalIncludesWarningShown":false}}}' > "$C1"
prov_begin --iid P4 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
    --field parent_created=true --scope user --class code --row workspace-trust
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove + parent_created: created parent left holding only empty defaults is dropped" "$(jq -c . "$C1")" '{"projects":{"/other":{"x":1}}}'
prov_read_cleanup

reset
printf '%s' '{"projects":{"/p":{"hasTrustDialogAccepted":true,"allowedTools":[]}}}' > "$C1"
prov_begin --iid P5 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
    --field parent_created=false --scope user --class code --row workspace-trust
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove control: a parent that pre-existed is kept even when only defaults remain" "$(jq -c . "$C1")" '{"projects":{"/p":{"allowedTools":[]}}}'
prov_read_cleanup

n=0
for v in false 0 '""' '[]' '{}' null; do
    n=$((n + 1))
    reset
    printf '{"projects":{"/p":{"hasTrustDialogAccepted":true,"allowedTools":[],"customFeatureEnabled":%s}}}' "$v" > "$C1"
    prov_begin --iid "P6-$n" --writer t
    prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
        --field parent_created=true --scope user --class code --row workspace-trust
    prov_end ok
    prov_read_load
    u=$(u_for --path "$C1")
    prov_read_apply "$u" remove
    check "json-key remove: an unknown key set to $v keeps the created parent" "$(jq -c . "$C1")" \
        "$(jq -c -n --argjson v "$v" '{projects: {"/p": {allowedTools: [], customFeatureEnabled: $v}}}')"
    prov_read_cleanup
done

reset
printf '%s' '{"projects":{"/p":{"hasTrustDialogAccepted":true,"projectOnboardingSeenCount":false}}}' > "$C1"
prov_begin --iid P7 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/hasTrustDialogAccepted --pre-absent --post-json true \
    --field parent_created=true --scope user --class code --row workspace-trust
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove: a known key holding another empty value keeps the created parent" "$(jq -c . "$C1")" '{"projects":{"/p":{"projectOnboardingSeenCount":false}}}'
prov_read_cleanup

reset
printf '%s' '{"projects":{"/p":{"mine":true,"allowedTools":[]}}}' > "$C1"
prov_begin --iid P8 --writer t
prov_record create json-key "$C1" --unit /projects/~1p/mine --pre-absent --post-json true \
    --field parent_created=true --scope user --class code --row other-row
prov_end ok
prov_read_load
u=$(u_for --path "$C1")
prov_read_apply "$u" remove
check "json-key remove: a non-workspace-trust unit does not sweep a parent holding empty keys" "$(jq -c . "$C1")" '{"projects":{"/p":{"allowedTools":[]}}}'
prov_read_cleanup

reset
S2="$w/settings2.json"
printf '{}\n' > "$S2"
elem='{"cmd":"a"}'
esha=$(prov_sha_json "$elem")
prov_begin --iid E1 --writer t
prov_record insert json-elem "$S2" --unit /hooks/PreToolUse --pre-absent --post-json "$elem" \
    --field container_created=true --field elem_sha="\"$esha\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"PreToolUse":[{"cmd":"a"}]}}' > "$S2"
prov_read_load
u=$(u_for --path "$S2")
check "json-elem insert: governed" "$(field "$u" .governed)" "true"
check "json-elem insert: current == elem sha" "$(prov_read_current "$u")" "$esha"
check "json-elem insert: verdict" "$(prov_read_verdict "$u")" "remove ours"
prov_read_apply "$u" remove
check "json-elem remove + container_created: container key gone" "$(jq -c . "$S2")" '{"hooks":{}}'
prov_read_cleanup

reset
S3="$w/settings3.json"
printf '{}\n' > "$S3"
elemA='{"cmd":"a"}'; shaA=$(prov_sha_json "$elemA")
elemB='{"cmd":"b"}'; shaB=$(prov_sha_json "$elemB")
prov_begin --iid J1 --writer t
prov_record insert json-elem "$S3" --unit /hooks/PreToolUse --pre-absent --post-json "$elemA" \
    --field container_created=true --field elem_sha="\"$shaA\"" --scope user --class code
prov_record replace json-elem "$S3" --unit /hooks/PreToolUse --pre-json "$elemA" --backup --post-json "$elemB" \
    --field elem_sha="\"$shaB\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"PreToolUse":[{"cmd":"b"}]}}' > "$S3"
prov_read_load
u=$(u_for --path "$S3")
check "json-elem replace chain: one unit (chain merged)" "$(prov_read_units --path "$S3" | wc -l | tr -d ' ')" "1"
check "json-elem replace chain: eff_pre is the insert's absent pre" "$(field "$u" '.eff_pre.state')" "absent"
check "json-elem replace chain: eff_post is the replace's post" "$(field "$u" '.eff_post.sha')" "$shaB"
check "json-elem replace chain: verdict (eff_pre absent -> ours)" "$(prov_read_verdict "$u")" "remove ours"
prov_read_cleanup

reset
S4="$w/settings4.json"
printf '{}\n' > "$S4"
ssobj='{"type":"command","command":"bash x/inject-initiative.sh"}'
sssha=$(prov_sha_json "$ssobj")
prov_begin --iid K1 --writer t
prov_record insert json-elem "$S4" --unit /hooks/SessionStart --pre-absent --post-json "$ssobj" \
    --field container_created=true --field elem_sha="\"$sssha\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash x/inject-initiative.sh"}]}]}}' > "$S4"
prov_read_load
u=$(u_for --path "$S4")
check "json-elem nested: current finds the nested hook object" "$(prov_read_current "$u")" "$sssha"
check "json-elem nested: verdict" "$(prov_read_verdict "$u")" "remove ours"
prov_read_apply "$u" remove
check "json-elem nested: removed + empty wrapper stanza pruned + created container dropped" "$(jq -c . "$S4")" '{"hooks":{}}'
prov_read_cleanup

reset
printf '{"hooks":{"SessionStart":[]}}\n' > "$S4"
prov_begin --iid K2 --writer t
prov_record insert json-elem "$S4" --unit /hooks/SessionStart --pre-absent --post-json "$ssobj" \
    --field elem_sha="\"$sssha\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash x/inject-initiative.sh"}]}]}}' > "$S4"
prov_read_load
u=$(u_for --path "$S4")
prov_read_apply "$u" remove
check "json-elem nested control: pre-existing container kept (empty)" "$(jq -c . "$S4")" '{"hooks":{"SessionStart":[]}}'
prov_read_cleanup

reset
prov_begin --iid G1 --writer t
prov_record register plugin - --unit himmel-ops@himmel --scope user --class state \
    --field preexisted=false --field cli_scope='"user"' --post-json '{"v":1}'
prov_record register plugin - --unit someone-elses@shop --scope user --class state \
    --field preexisted=true --field cli_scope='"user"' --post-json '{"v":1}'
prov_record register marketplace - --unit himmel --scope user --class state \
    --field preexisted=false --field cli_scope='"user"' --post-json '{"v":1}'
prov_end ok
prov_read_load
uours=$(prov_read_units --kind plugin | jq -c 'select(.unit=="himmel-ops@himmel")')
upre=$(prov_read_units --kind plugin | jq -c 'select(.unit=="someone-elses@shop")')
check "register plugin ours" "$(field "$uours" .ours)" "true"
check "register plugin ours -> verdict (legacy row, S16)" "$(prov_read_verdict "$uours")" "remove ours-unverified"
check "register plugin preexisted" "$(field "$upre" .ours)" "false"
check "register plugin preexisted -> verdict" "$(prov_read_verdict "$upre")" "keep preexisted"
ownedfile="$td/owned.tsv"
prov_read_owned "$ownedfile"
check "prov_read_owned: plugin row" "$(grep -c "$(printf 'plugin\thimmel-ops@himmel\tuser')" "$ownedfile")" "1"
check "prov_read_owned: marketplace row" "$(grep -c "$(printf 'marketplace\thimmel\tuser')" "$ownedfile")" "1"
check "prov_read_owned: preexisted plugin excluded" "$(grep -c 'someone-elses@shop' "$ownedfile")" "0"
prov_read_cleanup

reset
mkdir -p "$HOME/.claude/plugins"
mktfile="$HOME/.claude/plugins/known_marketplaces.json"
pfile="$HOME/.claude/plugins/installed_plugins.json"
printf '{"himmel":{"source":{"source":"directory","path":"/clone"}}}' > "$mktfile"
printf '{"version":2,"plugins":{"himmel-ops@himmel":[{"scope":"user"}]}}' > "$pfile"
mkt_json=$(jq -nc '{unit:"himmel"}')
mkt_tok_installtime=$(_provid_marketplace "$mkt_json")
plug_json=$(jq -nc '{unit:"himmel-ops@himmel", fields:{cli_scope:"user", project_path:"", marketplace:"himmel"}}')
plug_tok_installtime=$(_provid_plugin "$plug_json")
case "$mkt_tok_installtime" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) : ;; *) echo "FAIL - fixture setup: marketplace install-time token not hex: $mkt_tok_installtime" >&2; fails=$((fails+1)) ;; esac
case "$plug_tok_installtime" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) : ;; *) echo "FAIL - fixture setup: plugin install-time token not hex: $plug_tok_installtime" >&2; fails=$((fails+1)) ;; esac
prov_begin --iid S17-1 --writer t
prov_record register marketplace - --unit himmel --scope user --class code \
    --field preexisted=false --field cli_scope='"user"' --post-text "$mkt_tok_installtime" --field identity_v=1
prov_record register plugin - --unit himmel-ops@himmel --scope user --class code \
    --field preexisted=false --field cli_scope='"user"' --field 'marketplace="himmel"' --field 'project_path=""' \
    --post-text "$plug_tok_installtime" --field identity_v=1
prov_end ok
prov_read_load
umkt=$(prov_read_units --kind marketplace | jq -c 'select(.unit=="himmel")')
uplug=$(prov_read_units --kind plugin | jq -c 'select(.unit=="himmel-ops@himmel")')

printf '{"himmel":{"source":{"source":"directory","path":"/elsewhere"}}}' > "$mktfile"
check "S17 marketplace re-pointed: verdict" "$(prov_read_verdict "$umkt")" "keep user-modified"
check "S17 plugin (cascade via re-pointed marketplace): verdict" "$(prov_read_verdict "$uplug")" "keep user-modified"
ownedfile2="$td/owned-repointed.tsv"
prov_read_owned "$ownedfile2"
check "S17 prov_read_owned: re-pointed marketplace excluded" "$(grep -c 'himmel$' "$ownedfile2")" "0"
check "S17 prov_read_owned: cascaded plugin excluded" "$(grep -c 'himmel-ops@himmel' "$ownedfile2")" "0"

printf '{"himmel":{"source":{"source":"directory","path":"/clone"}}}' > "$mktfile"
check "S17 marketplace control (unchanged source): verdict" "$(prov_read_verdict "$umkt")" "remove ours"
check "S17 plugin control (marketplace unchanged): verdict" "$(prov_read_verdict "$uplug")" "remove ours"
ownedfile3="$td/owned-control.tsv"
prov_read_owned "$ownedfile3"
check "S17 prov_read_owned: control marketplace included" "$(grep -c "$(printf 'marketplace\thimmel\tuser')" "$ownedfile3")" "1"
check "S17 prov_read_owned: control plugin included" "$(grep -c "$(printf 'plugin\thimmel-ops@himmel\tuser')" "$ownedfile3")" "1"
prov_read_cleanup
rm -f "$mktfile" "$pfile"

reset
mkdir -p "$HOME/.claude/plugins"
pfile2="$HOME/.claude/plugins/installed_plugins.json"
projdir="$w/proj-A"
mkdir -p "$projdir/.claude"
printf '{}\n' > "$projdir/.claude/settings.json"
printf '{"version":2,"plugins":{"himmel-ops@himmel":[{"scope":"project","projectPath":"%s"},{"scope":"user"}]}}' "$projdir" > "$pfile2"
proj_json=$(jq -nc --arg p "$projdir" '{unit:"himmel-ops@himmel", fields:{cli_scope:"project", project_path:$p, marketplace:"himmel"}}')
user_json=$(jq -nc '{unit:"himmel-ops@himmel", fields:{cli_scope:"user", project_path:"", marketplace:"himmel"}}')
proj_tok=$(_provid_plugin "$proj_json")
user_tok=$(_provid_plugin "$user_json")
prov_begin --iid DS1 --writer t
prov_record register plugin "$projdir/.claude/settings.json" --unit himmel-ops@himmel --scope project --class code \
    --field preexisted=false --field cli_scope='"project"' --field marketplace='"himmel"' --field project_path="\"$projdir\"" \
    --post-text "$proj_tok" --field identity_v=1
prov_record register plugin "$HOME/.claude/settings.json" --unit himmel-ops@himmel --scope user --class code \
    --field preexisted=false --field cli_scope='"user"' --field marketplace='"himmel"' --field 'project_path=""' \
    --post-text "$user_tok" --field identity_v=1
prov_end ok
prov_read_load
units=$(prov_read_units --kind plugin | jq -c 'select(.unit=="himmel-ops@himmel")')
check "dual-scope: folds into TWO separate units" "$(printf '%s\n' "$units" | wc -l | tr -d ' ')" "2"
uproj=$(printf '%s\n' "$units" | jq -c 'select(.fields.cli_scope=="project")')
uuser=$(printf '%s\n' "$units" | jq -c 'select(.fields.cli_scope=="user")')
check "dual-scope: project unit keeps its own path" "$(field "$uproj" .path)" "$projdir/.claude/settings.json"
check "dual-scope: user unit keeps its own path" "$(field "$uuser" .path)" "$HOME/.claude/settings.json"
check "dual-scope: project unit verdicts remove ours" "$(prov_read_verdict "$uproj")" "remove ours"
check "dual-scope: user unit verdicts remove ours" "$(prov_read_verdict "$uuser")" "remove ours"
prov_read_cleanup

reset
prov_begin --iid LEG1 --writer t
{
    printf '%s\n' '{"t":"2026-09-21T00:00:00Z","iid":"LEG1","op":"register","kind":"plugin","path":"'"$w"'/legacy.json","unit":"legacy-plugin@shop","class":"code","preexisted":false,"post":{"sha":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"}}'
    printf '%s\n' '{"t":"2026-09-21T00:00:01Z","iid":"LEG1","op":"register","kind":"plugin","path":"'"$w"'/legacy.json","unit":"legacy-plugin@shop","class":"code","preexisted":false,"post":{"sha":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"}}'
} >> "$ledger"
prov_end ok
prov_read_load
check "legacy scope-less rows still fold into ONE unit" \
    "$(prov_read_units --kind plugin | jq -c 'select(.unit=="legacy-plugin@shop")' | wc -l | tr -d ' ')" "1"
prov_read_cleanup

reset
prov_begin --iid T1 --writer t
prov_record register tool - --unit some-tool --scope user --class state --post-json '{"v":1}'
prov_end ok
prov_read_load
u=$(u_for --kind tool)
check "kind tool -> class-keep" "$(prov_read_verdict "$u")" "keep class-keep"
prov_read_cleanup

reset
prov_begin --iid CS1 --writer t
prov_record replace tree "$w/cache-dir" --scope user --class state --row hud-config \
    --pre-json '{"a":1}' --post-json '{"a":2}'
prov_end ok
prov_read_load
u=$(u_for --kind tree)
check "class state -> skip" "$(prov_read_verdict "$u")" "skip class-state"
prov_read_cleanup

reset
prov_begin --iid D1 --writer t
printf 'x\n' > "$w/dry.txt"
prov_record create file "$w/dry.txt" --pre-absent --post-file "$w/dry.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/dry.txt")
before=$(prov_sha_file "$w/dry.txt")
out=$(prov_read_apply "$u" remove --dry-run)
check "dry-run apply: prints DRY" "$(printf '%s' "$out" | grep -c '^DRY: would remove')" "1"
check "dry-run apply: file untouched" "$([ -f "$w/dry.txt" ] && prov_sha_file "$w/dry.txt")" "$before"
prov_read_cleanup

reset
prov_read_load
check "session on a missing ledger: state" "$PROV_READ_STATE" "missing"
prov_read_session_begin wet --dry-run
check "session on a missing ledger: no ledger dir created" "$([ -e "$HIMMEL_PROVENANCE_DIR" ] && echo yes || echo no)" "no"
prov_read_cleanup

reset
prov_begin --iid SB1 --writer t
printf 'x\n' > "$w/s.txt"
prov_record create file "$w/s.txt" --pre-absent --post-file "$w/s.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/s.txt")
prov_read_session_begin wet --dry-run
check "session begin (wet): writes uninstall-begin" "$(tail -n1 "$ledger" | jq -r .op)" "uninstall-begin"
check "session begin (wet): mode recorded" "$(tail -n1 "$ledger" | jq -r .mode)" "wet"
prov_read_outcome removed "$u" ours
check "outcome row: op" "$(tail -n1 "$ledger" | jq -r .op)" "removed"
check "outcome row: reason" "$(tail -n1 "$ledger" | jq -r .reason)" "ours"
check "outcome row: ref points at the install row" "$(tail -n1 "$ledger" | jq -r .ref)" "SB1:2"
prov_read_session_end ok
check "session end: op" "$(tail -n1 "$ledger" | jq -r .op)" "uninstall-end"
check "session end: removed count" "$(tail -n1 "$ledger" | jq -r .removed)" "1"
prov_read_cleanup

reset
prov_begin --iid SD1 --writer t
printf 'x\n' > "$w/sd.txt"
prov_record create file "$w/sd.txt" --pre-absent --post-file "$w/sd.txt" --scope user --class code
prov_end ok
n0=$(wc -l < "$ledger" | tr -d ' ')
prov_read_load
u=$(u_for --path "$w/sd.txt")
prov_read_session_begin dry
prov_read_outcome removed "$u" ours
prov_read_session_end ok
check "dry session: no rows appended" "$(wc -l < "$ledger" | tr -d ' ')" "$n0"
check "dry session: counter still incremented" "$PROV_READ_N_REMOVED" "1"
prov_read_cleanup

reset
prov_begin --iid PB1 --writer t
printf 'one\n' > "$w/b1.txt"
snap3=$(mktemp "$td/snap3.XXXXXX") || exit 1; cp "$w/b1.txt" "$snap3"
printf 'one-new\n' > "$w/b1.txt"
prov_record replace file "$w/b1.txt" --pre-file "$snap3" --backup --post-file "$w/b1.txt" --scope user --class code
printf 'two\n' > "$w/b2.txt"
snap4=$(mktemp "$td/snap4.XXXXXX") || exit 1; cp "$w/b2.txt" "$snap4"
printf 'two-new\n' > "$w/b2.txt"
prov_record replace file "$w/b2.txt" --pre-file "$snap4" --backup --post-file "$w/b2.txt" --scope user --class code
prov_end ok
prov_read_load
u1=$(u_for --path "$w/b1.txt")
u2=$(u_for --path "$w/b2.txt")
bk1=$(field "$u1" '.eff_pre.backup')
bk2=$(field "$u2" '.eff_pre.backup')
prov_read_session_begin wet
prov_read_outcome failed "$u1" step-failed "$bk1"
prov_read_outcome restored "$u2" ours "$bk2"
prov_read_session_end ok
prov_read_prune_backups
check "prune_backups: failed unit's backup kept" "$([ -f "$bk1" ] && echo yes || echo no)" "yes"
check "prune_backups: restored (clean) unit's backup removed" "$([ -f "$bk2" ] && echo yes || echo no)" "no"
prov_read_cleanup
rm -f "$snap3" "$snap4"

reset
prov_begin --iid PB2 --writer t
printf 'k1\n' > "$w/k1.txt"
snap5=$(mktemp "$td/snap5.XXXXXX") || exit 1; cp "$w/k1.txt" "$snap5"
printf 'k1-new\n' > "$w/k1.txt"
prov_record replace file "$w/k1.txt" --pre-file "$snap5" --backup --post-file "$w/k1.txt" --scope user --class code
prov_end ok
prov_read_load
uk1=$(u_for --path "$w/k1.txt")
bkk1=$(field "$uk1" '.eff_pre.backup')
unrefbk="$(prov_dir)/provenance-backups/orphan.bak"
printf 'leftover\n' > "$unrefbk"
prov_read_session_begin wet
prov_read_outcome kept "$uk1" user-modified
prov_read_session_end ok
prov_read_prune_backups
check "codex-7: kept-outcome unit's backup survives prune" "$([ -f "$bkk1" ] && echo yes || echo no)" "yes"
check "codex-7: an unreferenced backup also survives prune" "$([ -f "$unrefbk" ] && echo yes || echo no)" "yes"
prov_read_cleanup
rm -f "$snap5"

reset
prov_begin --iid PB3 --writer t
printf 'r1\n' > "$w/r1.txt"
snap6=$(mktemp "$td/snap6.XXXXXX") || exit 1; cp "$w/r1.txt" "$snap6"
printf 'r1-new\n' > "$w/r1.txt"
prov_record replace file "$w/r1.txt" --pre-file "$snap6" --backup --post-file "$w/r1.txt" --scope user --class code
prov_end ok
prov_read_load
ur1=$(u_for --path "$w/r1.txt")
bkr1=$(field "$ur1" '.eff_pre.backup')
prov_read_session_begin wet
prov_read_outcome restored "$ur1" ours "$bkr1"
prov_read_session_end ok
prov_read_prune_backups
check "codex-7: restored-outcome unit's backup is deleted" "$([ -f "$bkr1" ] && echo yes || echo no)" "no"
prov_read_cleanup
rm -f "$snap6"

reset
S6="$w/settings6.json"
printf '{"env":{"K":"orig"}}\n' > "$S6"
prov_begin --iid JK1 --writer t
prov_record replace json-key "$S6" --unit /env/K --pre-json '"orig"' --backup --post-json '"new"' --scope user --class code
prov_end ok
printf '%s' '{"env":{"K":"new"}}' > "$S6"
prov_read_load
u=$(u_for --path "$S6")
bk=$(field "$u" '.eff_pre.backup')
printf 'not valid json{{{' > "$bk"
BEFORE6=$(cat "$S6")
prov_read_apply "$u" restore
rc6=$?
check "codex-3: restore with invalid-json backup returns non-zero" "$rc6" "1"
check "codex-3: target settings file byte-identical after the refused restore" "$(cat "$S6")" "$BEFORE6"
prov_read_cleanup

reset
prov_begin --iid FR1 --writer t
printf 'orig\n' > "$w/fr.txt"; chmod 640 "$w/fr.txt"
snap7=$(mktemp "$td/snap7.XXXXXX") || exit 1; cp -p "$w/fr.txt" "$snap7"
printf 'newer\n' > "$w/fr.txt"; chmod 644 "$w/fr.txt"
prov_record replace file "$w/fr.txt" --pre-file "$snap7" --backup --post-file "$w/fr.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/fr.txt")
bkfr=$(field "$u" '.eff_pre.backup')
BEFORE_FR=$(cat "$w/fr.txt")
mkdir -p "$td/nohash"
for tool in sha256sum shasum; do printf '#!/bin/sh\nexit 127\n' > "$td/nohash/$tool"; chmod +x "$td/nohash/$tool"; done
said=$(PATH="$td/nohash:$PATH" prov_read_apply "$u" restore 2>&1); rcno=$?
check "6110: file: without a checksum tool the restore is refused" "$rcno" "1"
check "6110: file: and the message names the missing checksum, not a mismatch" "$(printf '%s\n' "$said" | grep -c 'could not compute the checksum'):$(printf '%s\n' "$said" | grep -c 'does not match')" "1:0"
check "6110: file: and the target stays as it was" "$(cat "$w/fr.txt")" "$BEFORE_FR"
check "6110: file: and no staged copy is left" "$(find "$w" -name 'fr.txt.provread.*' | wc -l | tr -d ' ')" "0"
printf 'tampered\n' > "$bkfr"
prov_read_apply "$u" restore
rcfr=$?
check "R2-codex3: file restore with corrupted (bytes-altered) backup returns non-zero" "$rcfr" "1"
check "R2-codex3: file target untouched (not overwritten by the corrupted backup)" "$(cat "$w/fr.txt")" "$BEFORE_FR"
prov_read_cleanup
rm -f "$snap7"

reset
S8="$w/settings8.json"
printf '{"env":{"K":"orig"}}\n' > "$S8"
prov_begin --iid JK2 --writer t
prov_record replace json-key "$S8" --unit /env/K --pre-json '"orig"' --backup --post-json '"new"' --scope user --class code
prov_end ok
printf '%s' '{"env":{"K":"new"}}' > "$S8"
prov_read_load
u=$(u_for --path "$S8")
bkjk=$(field "$u" '.eff_pre.backup')
BEFORE_JK=$(cat "$S8")
said=$(PATH="$td/nohash:$PATH" prov_read_apply "$u" restore 2>&1); rcno=$?
check "6110: settings entry: without a checksum tool the restore is refused" "$rcno" "1"
check "6110: settings entry: and the message names the missing checksum, not a mismatch" "$(printf '%s\n' "$said" | grep -c 'could not compute the checksum'):$(printf '%s\n' "$said" | grep -c 'does not match')" "1:0"
check "6110: settings entry: and the target stays as it was" "$(cat "$S8")" "$BEFORE_JK"
printf '%s' '"tampered"' > "$bkjk"
prov_read_apply "$u" restore
rcjk=$?
check "R2-codex3: json-key restore with corrupted (wrong-value) backup returns non-zero" "$rcjk" "1"
check "R2-codex3: json-key target byte-identical after the refused restore" "$(cat "$S8")" "$BEFORE_JK"
prov_read_cleanup

reset
S9="$w/settings9.json"
printf '{}\n' > "$S9"
elemP='{"cmd":"pre"}'
elemQ='{"cmd":"post"}'; shaQ=$(prov_sha_json "$elemQ")
prov_begin --iid JE1 --writer t
prov_record replace json-elem "$S9" --unit /hooks/PreToolUse --pre-json "$elemP" --backup --post-json "$elemQ" \
    --field elem_sha="\"$shaQ\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"PreToolUse":[{"cmd":"post"}]}}' > "$S9"
prov_read_load
u=$(u_for --path "$S9")
bkje=$(field "$u" '.eff_pre.backup')
cp -p "$bkje" "$td/je1.bk.orig"
BEFORE_JE=$(cat "$S9")
PATH="$td/nohash:$PATH" prov_read_verdict "$u" >/dev/null 2>&1; rcno=$?
check "6110: hook entry: without a checksum tool it is not taken for absent" "$rcno" "1"
mkdir -p "$td/oncehash"
for tool in sha256sum shasum; do
    real=$(command -v "$tool") || continue
    cat > "$td/oncehash/$tool" <<EOF
#!/bin/sh
in=\$(cat)
[ "\$in" != '$elemQ' ] || exit 1
printf %s "\$in" | $real "\$@"
EOF
    chmod +x "$td/oncehash/$tool"
done
PATH="$td/oncehash:$PATH" prov_read_verdict "$u" >/dev/null 2>&1; rcno=$?
check "6110: hook entry: a checksum that fails only for this entry is not taken for absent" "$rcno" "1"
for action in remove restore; do
    said=$(PATH="$td/oncehash:$PATH" prov_read_apply "$u" "$action" 2>&1); rcno=$?
    check "6110: hook entry: $action: a checksum that fails only for this entry is an error and is named" \
        "$rcno|$(printf '%s\n' "$said" | grep -c 'could not compute the checksum of an entry')|$(cat "$S9")" "1|1|$BEFORE_JE"
done
said=$(PATH="$td/nohash:$PATH" prov_read_apply "$u" restore 2>&1); rcno=$?
check "6110: hook entry: without a checksum tool the restore is refused" "$rcno" "1"
check "6110: hook entry: and the message names the missing checksum, not a mismatch" "$(printf '%s\n' "$said" | grep -c 'could not compute the checksum'):$(printf '%s\n' "$said" | grep -c 'does not match')" "1:0"
check "6110: hook entry: and the target stays as it was" "$(cat "$S9")" "$BEFORE_JE"
printf '%s' '{"cmd":"tampered"}' > "$bkje"
prov_read_apply "$u" restore
rcje=$?
check "(1): json-elem restore with corrupted (wrong-element) backup returns non-zero" "$rcje" "1"
check "(1): json-elem target byte-identical after the refused restore" "$(cat "$S9")" "$BEFORE_JE"
cp -p "$td/je1.bk.orig" "$bkje"
prov_read_apply "$u" restore
rcje2=$?
check "(1) control: json-elem restore with the untouched backup succeeds" "$rcje2" "0"
check "(1) control: json-elem target holds the pre-element after the restore" "$(jq -c . "$S9")" '{"hooks":{"PreToolUse":[{"cmd":"pre"}]}}'
prov_read_cleanup
rm -f "$td/je1.bk.orig"

reset
S10="$w/settings10.json"
printf '{"env":null}\n' > "$S10"
prov_begin --iid NL1 --writer t
prov_record replace json-key "$S10" --unit /env --pre-json null --backup --post-json '{}' --scope user --class code
prov_end ok
printf '{"env":{}}\n' > "$S10"
prov_read_load
said=$(PATH="$td/nohash:$PATH" prov_read_drop_empty_if_ours "$S10" env 2>&1); rcno=$?
check "6110: empty block: without a checksum tool the block is reported as not put back" "$rcno" "3"
check "6110: empty block: and says why" "$(printf '%s\n' "$said" | grep -c 'could not compute a checksum')" "1"
check "6110: empty block: and the file stays as it was" "$(jq -c . "$S10")" '{"env":{}}'
cp "$PROV_READ_FOLD" "$td/fold.orig"
jq -c 'del(.eff_pre.sha)' "$td/fold.orig" > "$PROV_READ_FOLD"
bk10=$(field "$(u_for --path "$S10")" '.eff_pre.backup')
mv "$bk10" "$td/bk10.orig"
for state in missing empty damaged; do
    case "$state" in empty) : > "$bk10" ;; damaged) printf '{{{' > "$bk10" ;; esac
    said=$(prov_read_drop_empty_if_ours "$S10" env 2>&1)
    check "6110: old record without a checksum: a saved copy that is $state is named" "$(printf '%s\n' "$said" | grep -cF "is not put back as it was: the saved copy is missing or damaged: $bk10")" "1"
    check "6110: old record without a checksum: $state: the file stays as it was" "$(jq -c . "$S10")" '{"env":{}}'
done
printf '{}' > "$bk10"
check "6110 control: a saved copy that was an empty block is no fault" "$(prov_read_drop_empty_if_ours "$S10" env 2>&1)" ""
mv -f "$td/bk10.orig" "$bk10"
mv "$td/fold.orig" "$PROV_READ_FOLD"
prov_read_drop_empty_if_ours "$S10" env
check "6110 control: with a checksum tool the empty block is null again" "$(jq -c . "$S10")" '{"env":null}'
prov_read_cleanup

reset
S10="$w/settings10.json"
printf '{}\n' > "$S10"
elemA='{"cmd":"a"}'; shaA=$(prov_sha_json "$elemA")
elemB='{"cmd":"b"}'; shaB=$(prov_sha_json "$elemB")
prov_begin --iid CC1 --writer t
prov_record insert json-elem "$S10" --unit /hooks/PreToolUse --pre-absent --post-json "$elemA" \
    --field container_created=true --field elem_sha="\"$shaA\"" --scope user --class code
prov_record replace json-elem "$S10" --unit /hooks/PreToolUse --pre-json "$elemA" --backup --post-json "$elemB" \
    --field elem_sha="\"$shaB\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"PreToolUse":[{"cmd":"b"}]}}' > "$S10"
prov_read_load
u=$(u_for --path "$S10")
check "(3): folded chain carries container_created from the insert row" "$(field "$u" '.fields.container_created // false')" "true"
prov_read_apply "$u" remove
check "(3): remove drops the container the insert created" "$(jq -c . "$S10")" '{"hooks":{}}'
prov_read_cleanup

reset
S11="$w/settings11.json"
printf '{}\n' > "$S11"
prov_begin --iid CC2 --writer t
prov_record insert json-elem "$S11" --unit /hooks/PreToolUse --pre-absent --post-json "$elemA" \
    --field elem_sha="\"$shaA\"" --scope user --class code
prov_record replace json-elem "$S11" --unit /hooks/PreToolUse --pre-json "$elemA" --backup --post-json "$elemB" \
    --field elem_sha="\"$shaB\"" --scope user --class code
prov_end ok
printf '%s' '{"hooks":{"PreToolUse":[{"cmd":"b"}]}}' > "$S11"
prov_read_load
u=$(u_for --path "$S11")
check "(3) control: no container_created anywhere in the chain -> flag absent" "$(field "$u" '.fields.container_created // false')" "false"
prov_read_apply "$u" remove
check "(3) control: remove leaves the empty container" "$(jq -c . "$S11")" '{"hooks":{"PreToolUse":[]}}'
prov_read_cleanup

reset
prov_begin --iid PB4 --writer t
prov_end ok
prov_read_load
prov_read_session_begin wet
pbdir="$(prov_dir)/provenance-backups"
mkdir -p "$pbdir"
printf 'a\n' > "$pbdir/foo.bak"
printf 'b\n' > "$pbdir/foo.bak.extra"
prov_read_outcome restored '{}' ours "$pbdir/foo.bak.extra"
prov_read_session_end ok
prov_read_prune_backups
check "(4): finished foo.bak.extra is deleted" "$([ -f "$pbdir/foo.bak.extra" ] && echo yes || echo no)" "no"
check "(4): foo.bak (only a prefix of the finished name) survives" "$([ -f "$pbdir/foo.bak" ] && echo yes || echo no)" "yes"
prov_read_cleanup

reset
S7="$w/settings7.json"
prov_begin --iid ENV1 --writer t
prov_record create json-key "$S7" --unit /env --post-json '{}' --scope user --class code
prov_end ok
printf '%s' '{"env":{}}' > "$S7"
prov_read_load
prov_read_drop_env_if_ours "$S7"
check "codex-11: /env with no recorded eff_pre.state is kept, not dropped" "$(jq -r 'has("env")' "$S7")" "true"
prov_read_cleanup

reset
prov_begin --iid F1 --writer t
printf 'f1\n' > "$w/f1.txt"
prov_record create file "$w/f1.txt" --pre-absent --post-file "$w/f1.txt" --scope user --class code
printf '%s\n' '{"t":"2026-09-21T00:00:01Z","iid":"F1","op":"replace","kind":"file","path":"'"$w"'/f1.txt","unit":"","scope":"user","class":"code","pre":"not-an-object","post":{"sha":"x"},"writer":"t"}' >> "$ledger"
prov_end ok
prov_read_load
check "F1: fold failure -> state unparsable, not ok" "$PROV_READ_STATE" "unparsable"
check "F1: fold failure -> reason" "$PROV_READ_REASON" "the ledger could not be folded"
check "F1: fold failure -> fold left empty" "$(prov_read_units | wc -l | tr -d ' ')" "0"
prov_read_cleanup

reset
prov_begin --iid F2 --writer t
printf 'f2\n' > "$w/f2.txt"
prov_record create file "$w/f2.txt" --post-file "$w/f2.txt" --scope user --class code
prov_end ok
prov_read_load
u=$(u_for --path "$w/f2.txt")
check "F2: eff_pre is null, not an absent object" "$(field "$u" '.eff_pre')" "null"
check "F2: verdict is keep no-backup, not remove" "$(prov_read_verdict "$u")" "keep no-backup"
prov_read_cleanup

mkdir -p "$td/bin"
cat > "$td/bin/qmd" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$QMD_STUB_LOG"
[ -z "${QMD_STUB_RC:-}" ] || exit "$QMD_STUB_RC"
[ -z "${QMD_STUB_ABSENT:-}" ] || { printf 'Collection not found: %s\n' "$3" >&2; exit 1; }
case "$1 $2" in
    'collection show') printf 'Collection: %s\n  Path:     %s\n  Pattern:  **/*.md\n' "$3" "$QMD_STUB_PATH" ;;
    *) exit 2 ;;
esac
STUB
chmod 755 "$td/bin/qmd"
_s16_path_save="$PATH"
export PATH="$td/bin:$PATH" BUN_INSTALL="$td/no-bun" QMD_STUB_LOG="$td/qmd.log"
unset QMD_STUB_RC
tok_a=$(printf 'collection\nluna\n/vaultA\n**/*.md' | _prov_sha256)
col_unit() { prov_read_units --kind collection | jq -c 'select(.unit=="luna")'; }

reset
prov_begin --iid S16A --writer t
prov_record register collection - --unit luna --post-text "$tok_a" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false --field identity_v=1
prov_end ok
prov_read_load
u=$(col_unit)
check "S16 fold: ours_ids carries the identity row's post.sha" "$(field "$u" '.ours_ids | length')" "1"
export QMD_STUB_PATH=/vaultB
check "S16 (a): re-pointed collection -> keep user-modified" "$(prov_read_verdict "$u")" "keep user-modified"
prov_read_cleanup
prov_read_load
u=$(col_unit)
QMD_STUB_PATH=/vaultA
check "S16 (a) control: same collection -> remove ours" "$(prov_read_verdict "$u")" "remove ours"
prov_read_cleanup
prov_read_load
u=$(col_unit)
export QMD_STUB_ABSENT=1
check "S16: collection gone -> keep already-absent" "$(prov_read_verdict "$u")" "keep already-absent"
unset QMD_STUB_ABSENT
prov_read_cleanup

reset
prov_begin --iid S16C --writer t
prov_record register collection - --unit luna --post-text "$tok_a" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false --field identity_v=1
prov_end ok
prov_read_load
u=$(col_unit)
export QMD_STUB_RC=127
check "S16 (c): qmd exits 127 -> keep identity-unreadable" "$(prov_read_verdict "$u")" "keep identity-unreadable"
unset QMD_STUB_RC
prov_read_cleanup

reset
tok_b=$(printf 'collection\nluna\n/vaultB\n**/*.md' | _prov_sha256)
prov_begin --iid S16R --writer t
prov_record register collection - --unit luna --post-text "$tok_a" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false --field identity_v=1
prov_record register collection - --unit luna --post-text "$tok_b" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=true --field identity_v=1
prov_end ok
prov_read_load
u=$(col_unit)
QMD_STUB_PATH=/vaultB
check "S16: a later preexisted=true row never joins ours_ids" "$(field "$u" '.ours_ids | length')" "1"
check "S16: ... so the user's /vaultB still reads keep user-modified" "$(prov_read_verdict "$u")" "keep user-modified"
prov_read_cleanup

reset
prov_begin --iid S16B --writer t
prov_record register collection - --unit luna --post-text /vaultA --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false
prov_end ok
prov_read_load
u=$(col_unit)
check "S16 (b): legacy row -> ours_ids empty" "$(field "$u" '.ours_ids | length')" "0"
QMD_STUB_PATH=/vaultB
check "S16 (b): legacy row, live /vaultB -> keep user-modified" "$(prov_read_verdict "$u")" "keep user-modified"
prov_read_cleanup
prov_read_load
u=$(col_unit)
QMD_STUB_PATH=/vaultA
check "S16 (b): legacy row, live /vaultA -> remove ours" "$(prov_read_verdict "$u")" "remove ours"
prov_read_cleanup
prov_read_load
u=$(col_unit)
export QMD_STUB_RC=127
check "S16 (b): legacy row, qmd unreadable -> keep identity-unreadable" "$(prov_read_verdict "$u")" "keep identity-unreadable"
unset QMD_STUB_RC
prov_read_cleanup

reset
prov_begin --iid S16BR --writer t
prov_record register collection - --unit luna --post-text /vaultA --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false
prov_record register collection - --unit luna --post-text /vaultB --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=true
prov_end ok
prov_read_load
u=$(col_unit)
QMD_STUB_PATH=/vaultB
check "S16 (b): legacy preexisted=true row, live /vaultB -> keep user-modified" "$(prov_read_verdict "$u")" "keep user-modified"
prov_read_cleanup
prov_read_load
u=$(col_unit)
QMD_STUB_PATH=/vaultA
check "S16 (b): legacy preexisted=true row, live /vaultA -> remove ours" "$(prov_read_verdict "$u")" "remove ours"
prov_read_cleanup

reset
prov_begin --iid S16D --writer t
prov_record register plugin - --unit p@m --scope user --class state --field preexisted=false --field cli_scope='"user"'
prov_record register marketplace - --unit m --scope user --class state --field preexisted=false --field cli_scope='"user"'
prov_record register job - --unit HIMMEL-X --scope user --class code --field preexisted=false --field scheduler='"cron"'
prov_record register unit - --unit telegram-bridge.service --scope user --class code --field linger_preexisted=false
prov_end ok
prov_read_load
check "S16 (d): legacy plugin -> remove ours-unverified" "$(prov_read_verdict "$(prov_read_units --kind plugin)")" "remove ours-unverified"
check "S16 (d): legacy marketplace -> remove ours-unverified" "$(prov_read_verdict "$(prov_read_units --kind marketplace)")" "remove ours-unverified"
check "S16 (d): legacy job -> remove ours-unverified" "$(prov_read_verdict "$(prov_read_units --kind job)")" "remove ours-unverified"
check "S16 (e): unit register row -> skip delegated-file-row" "$(prov_read_verdict "$(prov_read_units --kind unit)")" "skip delegated-file-row"
prov_read_cleanup

reset
prov_begin --iid S16G --writer t
prov_record register git-hook - --unit pre-commit --scope clone --class code --field preexisted=false
prov_end ok
prov_read_load
check "S16 Q4: git-hook is not a register kind (ours is null)" "$(field "$(prov_read_units --kind git-hook)" .ours)" "null"
check "S16 Q4: git-hook is never removed by name" "$(prov_read_verdict "$(prov_read_units --kind git-hook)")" "keep already-absent"
prov_read_cleanup

reset
prov_begin --iid S16K --writer t
prov_record register collection - --unit luna --post-text "$tok_a" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false --field identity_v=1
prov_end ok
prov_read_load
_s16_fold="$PROV_READ_FOLD"
prov_read_verdict "$(col_unit)" >/dev/null
check "S16: the identity cache sits beside the fold" "$([ -d "$_s16_fold.identity.d" ] && echo yes)" "yes"
prov_read_cleanup
check "S16: prov_read_cleanup removes the identity cache" "$([ -e "$_s16_fold.identity.d" ] && echo yes || echo no)" "no"
export PATH="$_s16_path_save"

reset
prov_begin --iid SN1 --writer t
printf 'a-old\n' > "$w/sa.txt"
snap7=$(mktemp "$td/snap7.XXXXXX") || exit 1; cp "$w/sa.txt" "$snap7"
printf 'a-new\n' > "$w/sa.txt"
prov_record replace file "$w/sa.txt" --pre-file "$snap7" --backup --post-file "$w/sa.txt" --scope user --class code
printf 'c-new\n' > "$w/sc.txt"
prov_record create file "$w/sc.txt" --pre-absent --post-file "$w/sc.txt" --scope user --class code
printf 'k-new\n' > "$w/sk.txt"
prov_record create file "$w/sk.txt" --pre-absent --post-file "$w/sk.txt" --scope user --class code
prov_end ok
prov_read_load
usa=$(u_for --path "$w/sa.txt")
usc=$(u_for --path "$w/sc.txt")
usk=$(u_for --path "$w/sk.txt")
snsa=$(field "$usa" '.eff_snap')
snsc=$(field "$usc" '.eff_snap')
snsk=$(field "$usk" '.eff_snap')
check "S2c fold: eff_snap is the .ours path of the row that made eff_post" \
    "$([ -f "$snsa" ] && [ "$(cat "$snsa")" = "a-new" ] && echo yes || echo no)" "yes"
check "S2c fold: snap/snap_skip do not leak into .fields" \
    "$(printf '%s' "$usa" | jq -c '.fields | has("snap") or has("snap_skip")')" "false"
prov_read_session_begin wet
prov_read_outcome restored "$usa" ours "$(field "$usa" '.eff_pre.backup')"
prov_read_outcome removed "$usc" ours ""
prov_read_outcome kept "$usk" user-modified
prov_read_session_end ok
prov_read_prune_backups
check "S2c prune: restored unit's .ours snapshot is deleted" "$([ -f "$snsa" ] && echo yes || echo no)" "no"
check "S2c prune: removed create unit's .ours snapshot is deleted" "$([ -f "$snsc" ] && echo yes || echo no)" "no"
check "S2c prune: kept unit's .ours snapshot survives" "$([ -f "$snsk" ] && echo yes || echo no)" "yes"
prov_read_cleanup
rm -f "$snap7"

reset
prov_begin --iid SN2 --writer t
printf 'v1\n' > "$w/sv.txt"
prov_record create file "$w/sv.txt" --pre-absent --post-file "$w/sv.txt" --scope user --class code
snap8=$(mktemp "$td/snap8.XXXXXX") || exit 1; cp "$w/sv.txt" "$snap8"
printf 'v2\n' > "$w/sv.txt"
prov_record replace file "$w/sv.txt" --pre-file "$snap8" --backup --post-file "$w/sv.txt" --scope user --class code
prov_end ok
prov_read_load
usv=$(u_for --path "$w/sv.txt")
check "S2c fold: eff_snap follows the LAST row that produced eff_post" \
    "$(cat "$(field "$usv" '.eff_snap')")" "v2"
prov_read_cleanup
rm -f "$snap8"

reset
prov_begin --iid EPF --writer t
printf 'e-new\n' > "$w/ef.txt"
prov_record create file "$w/ef.txt" --pre-absent --post-file "$w/ef.txt" --scope user --class code
prov_end ok
prov_read_load
uef=$(u_for --path "$w/ef.txt" | jq -c '.eff_pre = false')
prov_read_session_begin dry
prov_read_outcome kept "$uef" user-modified
rep_ef=$(prov_read_reconcile_report 2>&1)
check "S3: a kept unit with eff_pre:false still reaches the report's NEEDS YOU" \
    "$(printf '%s\n' "$rep_ef" | grep -c -E '^  NEEDS YOU +1$')" "1"
check "S3: ... and its entry names the path and reason" "$(printf '%s\n' "$rep_ef" | grep -c -F "$w/ef.txt  file  changed since install")" "1"
prov_read_cleanup

reset
prov_begin --iid EPM --writer t
printf 'm-old\n' > "$w/mb.txt"
mb_snap=$(mktemp "$td/mb.XXXXXX") || exit 1; cp "$w/mb.txt" "$mb_snap"
printf 'm-new\n' > "$w/mb.txt"
prov_record replace file "$w/mb.txt" --pre-file "$mb_snap" --backup --post-file "$w/mb.txt" --scope user --class code
prov_end ok
prov_read_load
umb=$(u_for --path "$w/mb.txt")
mb_bk=$(printf '%s' "$umb" | jq -r '.eff_pre.backup')
prov_read_session_begin dry
prov_read_outcome kept "$umb" user-modified
rep_ok=$(prov_read_reconcile_report 2>&1)
check "S3: readable backup still gets its compare command" "$(printf '%s\n' "$rep_ok" | grep -c -F 'compare:  diff -u')" "1"
rm -f "$mb_bk"
prov_read_session_begin dry
prov_read_outcome kept "$umb" user-modified
rep_gone=$(prov_read_reconcile_report 2>&1)
check "S3: a missing backup gets no diff/cp command" "$(printf '%s\n' "$rep_gone" | grep -c -E 'compare:|take back what you had')" "0"
check "S3: ... and the report says the backup is unavailable" "$(printf '%s\n' "$rep_gone" | grep -c -F 'recorded backup is unavailable')" "1"
mb_ours=$(field "$umb" '.eff_snap')
check "3877h: a missing backup still names himmel's own version" "$([ -f "$mb_ours" ] && printf '%s\n' "$rep_gone" | grep -c -F "himmel's version:            $mb_ours")" "1"
check "3877: the heading of a dry run names no session that was never recorded" "$(printf '%s\n' "$rep_gone" | grep -c -E '^DRY: Reconcile report - 1 units$')" "1"
check "3877i: the held line counts himmel's own version too" "$(printf '%s\n' "$rep_ok" | grep -c -F "backups held: 1, and 1 of himmel's own versions (")" "1"
check "3877f: the take-back command also stops at a dangling .mine link" \
    "$(printf '%s\n' "$rep_ok" | grep -c -F "test ! -e $w/mb.txt.mine && test ! -L $w/mb.txt.mine && cp -p")" "1"
for why in preexisted class-keep; do
    prov_read_session_begin dry
    prov_read_outcome kept "$umb" "$why"
    check "3877 5b: a unit kept as $why does not count as held" "$(prov_read_reconcile_report 2>&1 | grep -c 'backups held')" "0"
done
mv "$w/mb.txt" "$w/mb.away"
prov_read_session_begin dry
mb_verdict=$(prov_read_verdict "$umb")
check "3877 5b: fixture: the file is gone" "$mb_verdict" "keep already-absent"
prov_read_outcome kept "$umb" "${mb_verdict#* }"
check "3877 5b: an already absent unit counts as held, as --purge-state sees it" "$(prov_read_reconcile_report 2>&1 | grep -c 'backups held: 1')" "1"
mv "$w/mb.away" "$w/mb.txt"
prov_read_session_begin dry
for long in y z w; do prov_read_outcome kept "$umb" user-modified "" "$(head -c 60000 /dev/zero | tr '\0' "$long")"; done
rep_long=$(prov_read_reconcile_report 2>&1)
check "3877: a long report shows all its entries" "$(printf '%s\n' "$rep_long" | grep -c -E 'y{60}|z{60}|w{60}')" "3"
check "3877: a long report still counts what is held" "$(printf '%s\n' "$rep_long" | grep -c 'backups held: 1')" "1"
printf 'not json\n' > "$w/fold-torn"
for odd_fold in torn missing; do
    rep_torn=$(PROV_READ_FOLD="$w/fold-$odd_fold" prov_read_reconcile_report 2>&1)
    check "3877: a $odd_fold install record does not look like no held backups" "$(printf '%s\n' "$rep_torn" | grep -c 'backups held: unknown')" "1"
    check "3877: a $odd_fold install record is a failed read, so --purge-state refuses" "$(PROV_READ_FOLD="$w/fold-$odd_fold" prov_read_units >/dev/null 2>&1 || echo refused)" "refused"
done
for path in $'/x/ends in a line break\n' "/x/it's" '/x/back\slash' ''; do
    back=""; eval "back=$(_provread_shq "$path"; printf x)"
    check "3877 2: $(printf '%q' "$path") comes back from its quoting" "$back" "${path}x"
done
prov_read_session_begin dry
prov_read_outcome failed "$umb" step-failed "" $'first line\nsecond line'
prov_read_outcome kept "$(printf '%s' "$umb" | jq -c '.path = "/x/two\nlines" | .unit = "/hooks" | .kind = "json-key"')" user-modified
rep_nl=$(prov_read_reconcile_report 2>&1)
check "3877e: a reason of two lines stays one entry" "$(printf '%s\n' "$rep_nl" | grep -A1 'why: first line' | grep -c -E '^           second line$')" "1"
check "3877e: a path with a line break stays one entry, and the unit is named" "$(printf '%s\n' "$rep_nl" | grep -c -F '/x/two\nlines  json-key  /hooks  changed since install')" "1"
prov_read_session_begin dry
prov_read_outcome kept "$(printf '%s' "$umb" | jq -c '.unit = "/a\u0000b" | .kind = "json-key"')" user-modified
prov_read_outcome kept "$(printf '%s' "$umb" | jq -c '.path = "/x/after-the-nul" | .unit = "/hooks" | .kind = "json-key"')" user-modified
check "3877e: a NUL in the ledger does not hide the entry after it" "$(prov_read_reconcile_report 2>&1 | grep -c -F '/x/after-the-nul  json-key  /hooks  changed since install')" "1"
prov_read_session_begin dry
prov_read_outcome kept "$(printf '%s' "$umb" | jq -c --arg readable "$w/mb.txt" '.path = "/x/a\u0000b" | .eff_pre.backup = $readable')" user-modified
check "3877e: a path with a NUL gets no command, as it would name another file" "$(prov_read_reconcile_report 2>&1 | grep -c -E 'compare:|take back what you had')" "0"
prov_read_session_begin dry
prov_read_outcome kept "$(printf '%s' "$umb" | jq -c --arg readable "$w/mb.txt" '.path = "/x/two\nlines" | .eff_pre.backup = $readable')" user-modified
rep_nl=$(prov_read_reconcile_report 2>&1)
check "3877e: a file whose name has a line break gets no command that spans lines" "$(printf '%s\n' "$rep_nl" | grep -c -E "^lines|compare:|take back what you had")" "0"
check "3877e: ... and is named for a look by hand" "$(printf '%s\n' "$rep_nl" | grep -c -F 'review it by hand: /x/two\nlines')" "1"
prov_read_cleanup
rm -f "$mb_snap"

reset
odd="$w/it's ü \\ a"$'\t'"tab.txt"
prov_begin --iid ODD --writer t
printf 'o-old\n' > "$odd"; odd_snap=$(mktemp "$td/odd.XXXXXX") || exit 1; cp "$odd" "$odd_snap"; printf 'o-new\n' > "$odd"
prov_record replace file "$odd" --pre-file "$odd_snap" --backup --post-file "$odd" --scope user --class code
prov_end ok
printf 'o-mine\n' > "$odd"
prov_read_load
prov_read_session_begin dry
prov_read_outcome kept "$(u_for --path "$odd")" user-modified
take_back=$(LC_ALL=C prov_read_reconcile_report 2>&1 | sed -n 's/^ *save yours, then take back what you had:  //p')
check "3877 2: no printed command uses quoting that fish cannot read" "$(printf '%s\n' "$take_back" | grep -c -F "\$'")" "0"
odd_dir="$(prov_dir)"; mkdir -p "$odd_dir/retained-plain" "$odd_dir/retained-a"$'\t'"tab"
rep_kept=$(export LC_ALL=C; prov_read_reconcile_report 2>&1)
check "3877 2: a folder from an earlier purge keeps its delete command" "$(printf '%s\n' "$rep_kept" | grep -c -F "(rm -rf $odd_dir/retained-plain when done)")" "1"
check "3877 2: a folder whose name fish could not read quoted is named without a command" "$(printf '%s\n' "$rep_kept" | grep -c -F "$odd_dir/retained-a"$'\t'"tab  (delete it by hand when done)")" "1"
rmdir "$odd_dir/retained-plain" "$odd_dir/retained-a"$'\t'"tab"
for sh in bash zsh fish; do
    command -v "$sh" >/dev/null 2>&1 || { [ "$sh" != bash ] && echo "SKIP - $sh is not here" && continue; }
    printf 'o-mine\n' > "$odd"; rm -f "$odd.mine"
    "$sh" -c "$take_back"; check "3877 2: the take-back command runs in $sh" "$(cat "$odd" "$odd.mine")" $'o-old\no-mine'
done
prov_read_cleanup
rm -f "$odd_snap"

tpl="$here/../../docs/setup/user-scope-claude-md-template.md"
blk_setup() {
    reset
    mkdir -p "$(dirname "$1")"
    [ $# -ge 2 ] && printf '%s' "$2" > "$1"
    ( . "$here/user-claude-md.sh"
      prov_begin --iid B1 --writer adopt.sh >/dev/null
      wire_user_claude_md "$tpl" "$1" >/dev/null 2>&1
      prov_end ok >/dev/null )
    prov_read_load
    ub=$(u_for --path "$1" --kind block)
}
bf="$w/blk/CLAUDE.md"
blk_setup "$bf"
check "block: the fold sees one governed block unit" "$(field "$ub" '.kind')" "block"
check "block: current is the sha of the BEGIN..END text on a clean file" \
    "$(prov_read_current "$ub")" "$(field "$ub" '.eff_post.sha')"
check "block: clean file -> remove ours" "$(prov_read_verdict "$ub")" "remove ours"
prov_read_apply "$ub" restore 2>/dev/null; check "block: restore is unsupported (rc 2)" "$?" 2
prov_read_apply "$ub" remove --dry-run >/dev/null; check "block: --dry-run rc 0" "$?" 0
check "block: --dry-run leaves the file" "$([ -e "$bf" ] && echo present || echo gone)" "present"
prov_read_apply "$ub" remove >/dev/null 2>&1; check "block: remove rc 0" "$?" 0
check "block: a file install created is removed with its block" "$([ -e "$bf" ] && echo present || echo gone)" "gone"
prov_read_cleanup

blk_setup "$bf" $'# mine\n'
prov_read_apply "$ub" remove >/dev/null 2>&1
check "block: remove from a user file restores the user's own bytes" "$(cat "$bf"; printf x)" "$(printf '# mine\nx')"
prov_read_cleanup

blk_setup "$bf" $'# mine\n'
awk '{print} /^<!-- BEGIN HIMMEL:working-principles -->$/{print "user line inside"}' "$bf" > "$bf.new" && mv "$bf.new" "$bf"
check "block: an edit inside -> keep user-modified" "$(prov_read_verdict "$ub")" "keep user-modified"
prov_read_apply "$ub" remove >/dev/null 2>&1; check "block: apply refuses a user-modified block (rc 1)" "$?" 1
check "block: the edited file is untouched by the refused apply" "$(grep -c 'user line inside' "$bf")" "1"
prov_read_cleanup

blk_setup "$bf" $'# mine\n'
grep -v '^<!-- END HIMMEL:working-principles -->$' "$bf" > "$bf.new" && mv "$bf.new" "$bf"
check "block: torn (no END) -> keep block-malformed" "$(prov_read_verdict "$ub")" "keep block-malformed"
prov_read_cleanup

blk_setup "$bf" $'# mine\n'
cat "$bf" "$bf" > "$bf.new" && mv "$bf.new" "$bf"
check "block: duplicated -> keep block-malformed" "$(prov_read_verdict "$ub")" "keep block-malformed"
prov_read_cleanup

blk_setup "$bf" $'# mine\n'
printf '# mine\n' > "$bf"
check "block: markers gone (user removed it) -> keep already-absent" "$(prov_read_verdict "$ub")" "keep already-absent"
prov_read_cleanup

blk_setup "$bf" $'# mine\n'
rm -f "$bf"
check "block: file gone -> keep already-absent" "$(prov_read_verdict "$ub")" "keep already-absent"
prov_read_cleanup

for original in '' $'\n' a $'a\n' $'a\n\n' $'a\n\n\n' $'a\n\nb' $'a\r' $'a\r\n'; do
    printf '%s' "$original" > "$w/original"
    blk_setup "$bf" "$original"
    prov_read_apply "$ub" remove >/dev/null 2>&1
    check "3877d: $(printf '%q' "$original") is byte-identical after insert and strip" "$(cmp -s "$w/original" "$bf" && echo same || echo differs)" "same"
    prov_read_cleanup
done
printf 'a\000' > "$w/original"; printf 'a\000' > "$bf"; blk_setup "$bf"
prov_read_apply "$ub" remove >/dev/null 2>&1
check "3877d: a file that ends in a NUL byte is byte-identical after insert and strip" "$(cmp -s "$w/original" "$bf" && echo same || echo differs)" "same"
prov_read_cleanup
rm -f "$bf"; blk_setup "$bf"
{ printf 'mine\n\n'; cat "$bf"; } > "$bf.new" && mv "$bf.new" "$bf"
prov_read_apply "$ub" remove >/dev/null 2>&1
check "3877d: a blank line the user put above a block in a file install created stays" "$(cat "$bf"; printf x)" $'mine\n\nx'
prov_read_cleanup

real_jq=$(command -v jq); mkdir -p "$td/latebin"
blk_setup "$bf" $'# mine\n'
cat > "$td/latebin/jq" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *'.fields.file_created == null'*) awk '{print} /^<!-- BEGIN HIMMEL:working-principles -->\$/{print "typed inside meanwhile"}' "$bf" > "$bf.new" && mv "$bf.new" "$bf" ;;
esac
exec "$real_jq" "\$@"
STUB
chmod +x "$td/latebin/jq"
( PATH="$td/latebin:$PATH"; prov_read_apply "$ub" remove ) >/dev/null 2>&1; rc_late=$?
check "3877c: an edit inside the block between the check and the strip stays" "$(grep -c 'typed inside meanwhile' "$bf")" "1"
check "3877c: and the strip says no (rc 1)" "$rc_late" "1"
prov_read_cleanup

echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
