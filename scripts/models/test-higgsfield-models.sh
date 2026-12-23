#!/usr/bin/env bash
set -uo pipefail

_here_dir="$(dirname -- "${BASH_SOURCE[0]}" && printf x)" || exit 2
_here_dir="${_here_dir%x}"
_here_dir="${_here_dir%$'\n'}"
case "$_here_dir" in
  /*|./*|../*) ;;
  *) _here_dir="./$_here_dir" ;;
esac
HERE="$(CDPATH='' cd -P -- "$_here_dir" >/dev/null && pwd -P && printf x)" || exit 2
HERE="${HERE%x}"
HERE="${HERE%$'\n'}"
CHECK="$HERE/check-higgsfield-models.sh"
CATALOG="$HERE/higgsfield-models.json"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }

# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir hf-models-test)" || exit 1
trap 'rm -rf "$T"' EXIT

if bash "$CHECK" >/dev/null 2>&1; then
  ok "offline catalog check passes on shipped higgsfield-models.json"
else
  bad "offline catalog check failed on shipped higgsfield-models.json"
fi

jq '[.models[] | {job_type, display_name, type}] + [{"job_type":"seedance_3_0","display_name":"Seedance 3.0","type":"video"}]' "$CATALOG" > "$T/live-new.json"
out="$(bash "$CHECK" --live-json "$T/live-new.json" 2>&1 || true)"
if grep -q 'NEW_MODEL.*seedance_3_0' <<< "$out"; then
  ok "live drift check flags newly shipped model (seedance_3_0)"
else
  bad "live drift check missed newly shipped model: $out"
fi

jq '[.models[:-1][] | {job_type, display_name, type}]' "$CATALOG" > "$T/live-removed.json"
removed_id="$(jq -r '.models[-1].job_type' "$CATALOG")"
out="$(bash "$CHECK" --live-json "$T/live-removed.json" 2>&1 || true)"
if grep -q "REMOVED_MODEL.*$removed_id" <<< "$out"; then
  ok "live drift check flags removed model ($removed_id)"
else
  bad "live drift check missed removed model ($removed_id): $out"
fi

jq '[.models[] | {job_type, display_name, type}]' "$CATALOG" > "$T/live-match.json"
if bash "$CHECK" --live-json "$T/live-match.json" >/dev/null 2>&1; then
  ok "live drift check passes when live catalog matches tracked models"
else
  bad "live drift check failed on matching snapshot"
fi

jq '.plugin_version = "9.9.9"' "$CATALOG" > "$T/bad-ver.json"
if ! bash "$CHECK" --catalog "$T/bad-ver.json" >/dev/null 2>&1; then
  ok "offline check refuses plugin_version mismatch"
else
  bad "offline check accepted mismatched plugin_version"
fi

expect() {
  local label="$1" want="$2" pat="$3" rc=0
  shift 3
  out="$(bash "$CHECK" "$@" 2>&1)" || rc=$?
  if [ "$rc" -eq "$want" ] && grep -q -e "$pat" <<< "$out"; then
    ok "$label"
  else
    bad "$label (rc=$rc): $out"
  fi
}

jq '.models[0].guide_ref = "references/absent.md"' "$CATALOG" > "$T/bad-ref.json"
jq '.models[0].guide_ref = "references/../SKILL.md"' "$CATALOG" > "$T/bad-escape.json"
jq '.models[0].guide_ref = "references/seedance.md\t"' "$CATALOG" > "$T/bad-tab-ref.json"
jq '.models[0].guide_ref = "references/a\\b.md"' "$CATALOG" > "$T/bad-bs-ref.json"
jq '.models[0].job_type = "zz_unmentioned"' "$CATALOG" > "$T/bad-mention.json"
jq '.models[0].job_type = "--help"' "$CATALOG" > "$T/bad-flag-jt.json"
jq '.models[0].job_type = "--help\nseedance_2_0"' "$CATALOG" > "$T/bad-multiline-jt.json"
jq 'del(.synced_at)' "$CATALOG" > "$T/bad-schema.json"
expect "missing guide_ref fails" 1 'missing guide_ref' --catalog "$T/bad-ref.json"
expect "escaping guide_ref fails" 1 'invalid guide_ref' --catalog "$T/bad-escape.json"
expect "tab guide_ref fails" 1 'catalog schema check failed' --catalog "$T/bad-tab-ref.json"
expect "backslash guide_ref fails" 1 'catalog schema check failed' --catalog "$T/bad-bs-ref.json"
expect "unmentioned job_type fails" 1 'zz_unmentioned: not mentioned' --catalog "$T/bad-mention.json"
expect "flag-shaped job_type fails" 1 '--help: not mentioned' --catalog "$T/bad-flag-jt.json"
expect "multiline job_type fails" 1 'catalog schema check failed' --catalog "$T/bad-multiline-jt.json"
expect "schema violation fails" 1 'catalog schema check failed' --catalog "$T/bad-schema.json"

mkdir -p "$T/sym-repo/scripts/models" \
  "$T/sym-repo/marketplace/plugins/higgsfield-prompting/.claude-plugin" \
  "$T/sym-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting" \
  "$T/outside-refs"
cp "$CHECK" "$T/sym-repo/scripts/models/check-higgsfield-models.sh"
cp "$HERE/../../marketplace/plugins/higgsfield-prompting/.claude-plugin/plugin.json" \
  "$T/sym-repo/marketplace/plugins/higgsfield-prompting/.claude-plugin/plugin.json"
cp "$HERE/../../marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/SKILL.md" \
  "$T/sym-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/SKILL.md"
ln -s "$T/outside-refs" "$T/sym-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/references"
sym_rc=0
sym_out="$(bash "$T/sym-repo/scripts/models/check-higgsfield-models.sh" --catalog "$CATALOG" 2>&1)" || sym_rc=$?
if [ "$sym_rc" -eq 2 ] && grep -q -e 'invalid references dir' <<< "$sym_out"; then
  ok "symlinked references root exits 2"
else
  bad "symlinked references root exits 2 (rc=$sym_rc): $sym_out"
fi

mkdir -p "$T/sym-skillmd-repo/scripts/models" \
  "$T/sym-skillmd-repo/marketplace/plugins/higgsfield-prompting/.claude-plugin" \
  "$T/sym-skillmd-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/references"
cp "$CHECK" "$T/sym-skillmd-repo/scripts/models/check-higgsfield-models.sh"
cp "$HERE/../../marketplace/plugins/higgsfield-prompting/.claude-plugin/plugin.json" \
  "$T/sym-skillmd-repo/marketplace/plugins/higgsfield-prompting/.claude-plugin/plugin.json"
cp "$HERE/../../marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/references/"*.md \
  "$T/sym-skillmd-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/references/"
ln -s "$HERE/../../marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/SKILL.md" \
  "$T/sym-skillmd-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting/SKILL.md"
sym_rc=0
sym_out="$(bash "$T/sym-skillmd-repo/scripts/models/check-higgsfield-models.sh" --catalog "$CATALOG" 2>&1)" || sym_rc=$?
if [ "$sym_rc" -eq 2 ] && grep -q -e 'invalid SKILL.md' <<< "$sym_out"; then
  ok "symlinked SKILL.md exits 2"
else
  bad "symlinked SKILL.md exits 2 (rc=$sym_rc): $sym_out"
fi

mkdir -p "$T/sym-skilldir-repo/scripts/models" \
  "$T/sym-skilldir-repo/marketplace/plugins/higgsfield-prompting/.claude-plugin" \
  "$T/sym-skilldir-repo/marketplace/plugins/higgsfield-prompting/skills"
cp "$CHECK" "$T/sym-skilldir-repo/scripts/models/check-higgsfield-models.sh"
cp "$HERE/../../marketplace/plugins/higgsfield-prompting/.claude-plugin/plugin.json" \
  "$T/sym-skilldir-repo/marketplace/plugins/higgsfield-prompting/.claude-plugin/plugin.json"
ln -s "$HERE/../../marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting" \
  "$T/sym-skilldir-repo/marketplace/plugins/higgsfield-prompting/skills/higgsfield-prompting"
sym_rc=0
sym_out="$(bash "$T/sym-skilldir-repo/scripts/models/check-higgsfield-models.sh" --catalog "$CATALOG" 2>&1)" || sym_rc=$?
if [ "$sym_rc" -eq 2 ] && grep -q -e 'invalid skill dir' <<< "$sym_out"; then
  ok "symlinked skill dir exits 2"
else
  bad "symlinked skill dir exits 2 (rc=$sym_rc): $sym_out"
fi

cp "$CATALOG" "$T/-cat.json"
cp "$T/live-match.json" "$T/-live.json"
dash_rc=0
dash_out="$(CDPATH='' cd -P -- "$T" >/dev/null && bash "$CHECK" --catalog -cat.json --live-json -live.json 2>&1)" || dash_rc=$?
if [ "$dash_rc" -eq 0 ] && grep -q -e '^OK higgsfield-models' <<< "$dash_out"; then
  ok "dash-prefixed catalog and live-json paths succeed"
else
  bad "dash-prefixed catalog and live-json paths succeed (rc=$dash_rc): $dash_out"
fi

mkdir -p "$T/dash-cat"
cp "$CATALOG" "$T/dash-cat/-"
lcat_rc=0
lcat_out="$(CDPATH='' cd -P -- "$T/dash-cat" >/dev/null && bash "$CHECK" --catalog - </dev/null 2>&1)" || lcat_rc=$?
if [ "$lcat_rc" -eq 0 ] && grep -q -e '^OK higgsfield-models' <<< "$lcat_out"; then
  ok "literal - catalog path reads file not stdin"
else
  bad "literal - catalog path reads file not stdin (rc=$lcat_rc): $lcat_out"
fi

cp "$T/live-match.json" "$T/unreadable.json"
chmod 000 "$T/unreadable.json"
if [ ! -r "$T/unreadable.json" ]; then
  unr_rc=0
  unr_out="$(bash "$CHECK" --live-json "$T/unreadable.json" 2>&1)" || unr_rc=$?
  if [ "$unr_rc" -eq 2 ] && grep -q -E 'unreadable live json|failed to read live json' <<< "$unr_out"; then
    ok "unreadable live-json exits 2 cleanly"
  else
    bad "unreadable live-json exits 2 cleanly (rc=$unr_rc): $unr_out"
  fi
fi
chmod 644 "$T/unreadable.json"

mkdir -p "$T/live-dir"
expect "directory passed as --live-json exits 2" 2 'missing live json' --live-json "$T/live-dir"

mkdir -p "$T/cdpath-decoy/sym-models"
ln -s "$HERE" "$T/sym-models"
cdp_rc=0
cdp_out="$(CDPATH='' cd -P -- "$T" >/dev/null && CDPATH="$T/cdpath-decoy:." bash sym-models/check-higgsfield-models.sh 2>&1)" || cdp_rc=$?
if [ "$cdp_rc" -eq 0 ] && grep -q -e '^OK higgsfield-models' <<< "$cdp_out"; then
  ok "CDPATH and symlinked invocation path resolve physically"
else
  bad "CDPATH and symlinked invocation path resolve physically (rc=$cdp_rc): $cdp_out"
fi

ln -s "$HERE" "$T/-"
dashdir_rc=0
dashdir_out="$(CDPATH='' cd -P -- "$T" >/dev/null && OLDPWD=/ bash -- -/check-higgsfield-models.sh 2>&1)" || dashdir_rc=$?
if [ "$dashdir_rc" -eq 0 ] && grep -q -e '^OK higgsfield-models' <<< "$dashdir_out"; then
  ok "dash-named directory invocation ignores OLDPWD"
else
  bad "dash-named directory invocation ignores OLDPWD (rc=$dashdir_rc): $dashdir_out"
fi
expect "unknown option exits 2" 2 'unknown option' --nope
expect "--live-json without a path exits 2" 2 'missing path after --live-json' --live-json
expect "--catalog without a path exits 2" 2 'missing path after --catalog' --catalog
expect "missing catalog exits 2" 2 'missing catalog' --catalog "$T/absent.json"
expect "missing live json exits 2" 2 'missing live json' --live-json "$T/absent.json"
expect "--help prints usage" 0 '^Usage:' --help

mkdir "$T/bin"
printf '#!/usr/bin/env bash\ncat %q\n' "$T/live-match.json" > "$T/bin/higgsfield"
chmod +x "$T/bin/higgsfield"
PATH="$T/bin:$PATH" expect "--live reads the higgsfield CLI" 0 '^OK higgsfield-models' --live

: > "$T/live-empty.json"
printf 'not json' > "$T/live-garbled.json"
expect "empty live snapshot fails" 2 'live drift comparison failed' --live-json "$T/live-empty.json"
expect "malformed live snapshot fails" 2 'live drift comparison failed' --live-json "$T/live-garbled.json"
expect "empty --live-json path exits 2" 2 'missing path after --live-json' --live-json ''
printf '#!/usr/bin/env bash\ncat %q\nexit 1\n' "$T/live-match.json" > "$T/bin/higgsfield"
PATH="$T/bin:$PATH" expect "failing higgsfield CLI fails" 2 'higgsfield model list failed' --live

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
