#!/usr/bin/env bash
# test-adopt-provenance.sh — the settings merge and the provenance ledger scenarios.
# shellcheck disable=SC2154 # the fixture, sourced below, assigns work/adopt/pchome and the rest
set -euo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"


p2892="$work/proj-2892"; mkdir -p "$p2892/.claude"
cat > "$p2892/.claude/settings.json" <<'JSON'
{
  "hooks": {
    "PreToolUse": [
      {"matcher":"WebFetch|WebSearch","hooks":[{"type":"command","command":"bash \"/opt/foreign/hooks/foreign-guard.sh\"","timeout":90}]},
      {"matcher":"Edit|Write|MultiEdit|NotebookEdit|Glob","hooks":[
        {"type":"command","command":"bash \"/old/clone/scripts/hooks/block-edit-on-main.sh\"","timeout":60},
        {"type":"command","command":"bash \"/opt/foreign/hooks/co-located.sh\"","timeout":45}
      ]}
    ]
  }
}
JSON
cp "$p2892/.claude/settings.json" "$work/2892-seed.json"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$p2892" >/dev/null
s2892="$p2892/.claude/settings.json"

before_a=$(jq -Sc '.hooks.PreToolUse[0]' "$work/2892-seed.json")
after_a=$(jq -Sc '.hooks.PreToolUse[0]' "$s2892")
[ "$before_a" = "$after_a" ] \
  || fail "(a): the foreign PreToolUse stanza was not preserved byte-for-byte at its original index — before=$before_a after=$after_a"

before_b=$(jq -Sc '.hooks.PreToolUse[1].hooks[1]' "$work/2892-seed.json")
after_b=$(jq -Sc '.hooks.PreToolUse[1].hooks[0]' "$s2892")
[ "$before_b" = "$after_b" ] \
  || fail "(b): the co-located foreign hook entry was not preserved byte-for-byte in place — before=$before_b after=$after_b"
[ "$(jq -c '.hooks.PreToolUse[1] | [.matcher, (.hooks | length)]' "$s2892")" = '["Edit|Write|MultiEdit|NotebookEdit|Glob",1]' ] \
  || fail "(b): the co-located foreign hook did not keep the tools it had, alone (got: $(jq -c '.hooks.PreToolUse[1]' "$s2892"))"

[ "$(jq -r '.hooks.PreToolUse[2].matcher' "$s2892")" = "Edit|Write|MultiEdit|NotebookEdit|Glob|StrReplace|Delete|EditNotebook" ] \
  || fail "(c): the adopter's tools did not stay beside those of Grok Build (got: $(jq -r '.hooks.PreToolUse[2].matcher' "$s2892"))"
[ "$(jq -r '.hooks.PreToolUse[2].hooks[0].timeout' "$s2892")" = "60" ] \
  || fail "(c): the adopter's timeout was reset (got: $(jq -r '.hooks.PreToolUse[2].hooks[0].timeout' "$s2892"))"
c2892=$(jq -r '.hooks.PreToolUse[2].hooks[0].command' "$s2892")
# shellcheck disable=SC2016  # literal $CLAUDE_PROJECT_DIR (the project-scope prefix), not an expansion
case "$c2892" in
  'if [ -f "$CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh" ]; then if [ -f "$CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh" ]; then bash "$CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh" "$CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh"; else echo "himmel: $CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh is missing, so the call was refused. Run the himmel install for this project again." >&2; exit 2; fi; else echo "himmel: hook script missing ($CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)" >&2; exit 0; fi') : ;;
  *) fail "(c): the himmel-owned command was not repointed at this install's prefix (got: $c2892)" ;;
esac

[ "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-edit-on-main"))] | length' "$s2892")" = "1" ] \
  || fail "(d): expected exactly one block-edit-on-main entry after the merge"
[ "$(jq '.hooks.PreToolUse | length' "$s2892")" = "7" ] \
  || fail "(d): expected 7 PreToolUse stanzas (2 seeded, one of them split in two, + the 4 genuinely-absent himmel hooks appended), got $(jq '.hooks.PreToolUse | length' "$s2892")"
echo "ok: the hook block merges into an existing settings.json (foreign matcher + co-located entry + adopter matcher/timeout preserved; himmel command repointed in place)"

prov_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
prov_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }
prov_row() { jq -c --arg s "$2" 'select(.kind=="file" and (.path|endswith($s)))' "$1" | tail -n 1; }

p4home="$work/p4-home"; mkdir -p "$p4home"
p4led="$work/p4-ledger"
p4proj="$work/p4-proj"; mkdir -p "$p4proj/scripts"
printf '#!/bin/sh\necho user-owned worktree.sh\n' > "$p4proj/scripts/worktree.sh"
chmod 0755 "$p4proj/scripts/worktree.sh"
p4seed_sha="$(prov_sha "$p4proj/scripts/worktree.sh")"
HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4led" bash "$adopt" --profile core --scope project --target "$p4proj" >/dev/null
[ -s "$p4led/provenance.jsonl" ] || fail "S4: copy_portable wrote no ledger"
row="$(prov_row "$p4led/provenance.jsonl" /scripts/worktree.sh)"
[ -n "$row" ] || fail "S4: no file row for the overwritten scripts/worktree.sh"
[ "$(jq -r '[.op,.class,.scope,.manifest_row,.pre.state,.pre.sha,.pre.mode]|join(",")' <<< "$row")" = "replace,code,project,adopter-scripts,present,$p4seed_sha,0755" ] \
  || fail "S4: overwritten worktree.sh row wrong: $row"
p4bk="$(jq -r '.pre.backup' <<< "$row")"
[ "$([ -f "$p4bk" ] && prov_sha "$p4bk")" = "$p4seed_sha" ] \
  || fail "S4: the backup is missing or is not the user's original bytes ($p4bk)"
[ "$(prov_mode "$p4bk")" = "755" ] || fail "S4: the backup lost the user's mode"
[ "$(jq -r '.post.sha' <<< "$row")" = "$(prov_sha "$repo_root/scripts/worktree.sh")" ] \
  || fail "S4: post.sha is not the himmel copy's sha"
row="$(prov_row "$p4led/provenance.jsonl" /scripts/hooks/block-edit-on-main.sh)"
[ "$(jq -r '[.op,.pre.state,.class]|join(",")' <<< "$row")" = "create,absent,code" ] \
  || fail "S4: a copy into a clean target must be a create row: $row"
listed() { awk -v list="$1" '$0 == list "=(" { f = 1; next } f && /^\)/ { exit } f { n++ } END { print n + 0 }' "$adopt"; }
skills=("$repo_root"/templates/project-skills/*/SKILL.md)
p4rows=$(($(listed PORTABLE_FILES) + 2 * ${#skills[@]} + 2))
if command -v codex >/dev/null 2>&1; then
  p4rows=$((p4rows - 1))
  if command -v node >/dev/null 2>&1; then p4rows=$((p4rows + $(listed CODEX_FILES))); fi
fi
[ "$(jq -sr '[.[]|select(.kind=="file" and .manifest_row=="adopter-scripts")]|length' "$p4led/provenance.jsonl")" = "$p4rows" ] \
  || fail "S4: expected $p4rows file rows (the list in adopt.sh, each skill in two places, the trust policy seed, and the Codex files with codex and node on PATH or the Claude-only overlay seed without codex)"
echo "ok: S4 copy_portable records create + replace rows; the user's bytes and mode are backed up"
[ "$(jq -sr '[([.[]|select(.manifest_row=="adopter-scripts")|.iid]|unique|length),(map(select(.op=="install-begin")|.iid)==map(select(.op=="install-end" and .status=="ok")|.iid))]|join(",")' "$p4led/provenance.jsonl")" = "2,true" ] \
  || fail "S4: the files of an install must be in two sessions of the record, the first file and the rest, each closed with ok"
echo "ok: S4 the files of an install are in two sessions of the record, the first file and the rest"

p4bk_count="$(find "$p4led/provenance-backups" -type f | wc -l | tr -d ' ')"
HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4led" bash "$adopt" --profile core --scope project --target "$p4proj" >/dev/null
row="$(prov_row "$p4led/provenance.jsonl" /scripts/worktree.sh)"
[ "$(jq -r '[.op,.pre.sha,(.pre.backup|tostring)]|join(",")' <<< "$row")" = "noop,$(jq -r .post.sha <<< "$row"),null" ] \
  || fail "S4: a re-run over our own copy must record noop with no backup: $row"
[ "$(find "$p4led/provenance-backups" -type f | wc -l | tr -d ' ')" = "$p4bk_count" ] \
  || fail "S4: a noop re-run must not take another backup"
echo "ok: S4 re-run records noop, takes no backup"

p4dry="$work/p4-dry"; mkdir -p "$p4dry"
p4lines="$(wc -l < "$p4led/provenance.jsonl" | tr -d ' ')"
out=$(HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4led" bash "$adopt" --profile core --scope project --target "$p4dry" --dry-run 2>&1)
[ "$(wc -l < "$p4led/provenance.jsonl" | tr -d ' ')" = "$p4lines" ] || fail "S4: --dry-run appended to the ledger"
grepq "$out" 'DRY: record create file' || fail "S4: --dry-run did not say what it would record: $out"
[ ! -e "$p4dry/scripts/worktree.sh" ] || fail "S4: --dry-run copied a file"
echo "ok: S4 --dry-run records nothing"

p6home="$work/p6-home"; mkdir -p "$p6home"
p6led="$work/p6-ledger"
p6proj="$work/p6-proj"; mkdir -p "$p6proj/scripts"
printf '#!/bin/sh\necho user-owned worktree.sh\n' > "$p6proj/scripts/worktree.sh"
chmod 0755 "$p6proj/scripts/worktree.sh"
p6sha="$(prov_sha "$p6proj/scripts/worktree.sh")"
p6bin="$work/p6-bin"; mkdir -p "$p6bin"
# shellcheck disable=SC2016 # the stub's $1 and $@ must stay literal
printf '#!/bin/sh\ncase "${1:-}" in */adopt-copy.XXXXXX) exit 1;; esac\nPATH="${PATH#*:}" exec mktemp "$@"\n' > "$p6bin/mktemp"
chmod +x "$p6bin/mktemp"
set +e
out=$(PATH="$p6bin:$PATH" HOME="$p6home" HIMMEL_PROVENANCE_DIR="$p6led" bash "$adopt" --profile core --scope project --target "$p6proj" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "adopt exited 0 although it could not back up an existing file: $out"
[ "$(prov_sha "$p6proj/scripts/worktree.sh")" = "$p6sha" ] \
  || fail "the user's worktree.sh was overwritten although the snapshot failed"
grepq "$out" 'not replaced.*scripts/worktree.sh' \
  || fail "the refused file is not listed: $out"
echo "ok: a failed snapshot leaves the user's file untouched, lists it, exits non-zero"

p6cp="$work/p6-cp-bin"; mkdir -p "$p6cp"
# shellcheck disable=SC2016 # the stub's $# and $@ must stay literal
printf '#!/bin/sh\nfor a; do last="$a"; done\ncase "$1:$last" in */scripts/worktree.sh:./.adopt-new.*) : > "$last"; exit 1;; esac\nPATH="${PATH#*:}" exec cp "$@"\n' > "$p6cp/cp"
chmod +x "$p6cp/cp"
set +e
out=$(PATH="$p6cp:$PATH" HOME="$p6home" HIMMEL_PROVENANCE_DIR="$p6led" bash "$adopt" --profile core --scope project --target "$p6proj" 2>&1); rc=$?
set -e
[ "$(prov_sha "$p6proj/scripts/worktree.sh")" = "$p6sha" ] \
  || fail "a failed copy left the user's worktree.sh truncated: $out"
[ "$rc" -ne 0 ] || fail "adopt exited 0 although a copy failed: $out"
grepq "$out" 'not replaced.*scripts/worktree.sh' \
  || fail "the file whose copy failed is not listed: $out"
echo "ok: a failed copy restores the user's file from the snapshot, lists it, exits non-zero"

out=$(HOME="$p6home" HIMMEL_PROVENANCE_DIR="$p6led" bash "$adopt" --profile core --scope project --target "$p6proj" 2>&1)
p6bk="$(jq -r '.pre.backup' <<< "$(prov_row "$p6led/provenance.jsonl" /scripts/worktree.sh)")"
grepq "$out" "replaced scripts/worktree.sh (backed up to $p6bk)" \
  || fail "a replace must print the file and its backup path ($p6bk): $out"
[ "$(prov_sha "$p6bk")" = "$p6sha" ] || fail "the backup is not the user's original bytes"
out=$(HOME="$p6home" HIMMEL_PROVENANCE_DIR="$p6led" bash "$adopt" --profile core --scope project --target "$p6proj" 2>&1)
! grepq "$out" 'replaced scripts/worktree.sh' || fail "a noop re-run must not report a replace: $out"
echo "ok: a replace prints the file and its backup path; a re-run is silent"

printf '#!/bin/sh\necho user-owned worktree.sh\n' > "$p6proj/scripts/worktree.sh"
out=$(HOME="$p6home" HIMMEL_PROVENANCE_DIR="$p6led" bash "$adopt" --profile core --scope project --target "$p6proj" --dry-run 2>&1)
grepq "$out" 'would replace scripts/worktree.sh (backed up to ' \
  || fail "--dry-run must say 'would replace X (backed up to ...)': $out"
[ "$(prov_sha "$p6proj/scripts/worktree.sh")" = "$p6sha" ] || fail "--dry-run changed the file"
echo "ok: --dry-run reports would-replace"
rm "$p6proj/scripts/worktree.sh"
out=$(HOME="$p6home" HIMMEL_PROVENANCE_DIR="$p6led" bash "$adopt" --profile core --scope project --target "$p6proj" --dry-run 2>&1)
grepq "$out" 'would add scripts/worktree.sh' || fail "--dry-run must name a copy that is missing: $out"
[ ! -e "$p6proj/scripts/worktree.sh" ] || fail "--dry-run wrote the missing copy"
echo "ok: --dry-run reports would-add"

p7home="$work/p7-home"; mkdir -p "$p7home"
p7led="$work/p7-ledger"
p7proj="$work/p7-proj"; mkdir -p "$p7proj/scripts/hooks"
printf 'outside-owned\n' > "$work/p7-victim"
ln -s "$work/p7-victim" "$p7proj/scripts/worktree.sh"
ln -s "$work/p7-dangling" "$p7proj/scripts/hooks/block-edit-on-main.sh"
set +e
out=$(HOME="$p7home" HIMMEL_PROVENANCE_DIR="$p7led" bash "$adopt" --profile core --scope project --target "$p7proj" 2>&1); rc=$?
set -e
[ "$(cat "$work/p7-victim")" = "outside-owned" ] || fail "S7: a symlink at a copy destination was written through to its target: $out"
[ ! -e "$work/p7-dangling" ] || fail "S7: a dangling symlink at a copy destination was written through and created its target: $out"
[ -L "$p7proj/scripts/worktree.sh" ] && [ -L "$p7proj/scripts/hooks/block-edit-on-main.sh" ] || fail "S7: the destination symlinks were replaced: $out"
[ "$rc" -ne 0 ] || fail "S7: adopt exited 0 although it refused copy destinations: $out"
grepq "$out" 'not replaced.*scripts/worktree.sh.*symlink' || fail "S7: the refused symlink destination is not listed: $out"
grepq "$out" 'not replaced.*scripts/hooks/block-edit-on-main.sh.*symlink' || fail "S7: the refused dangling symlink destination is not listed: $out"
[ -f "$p7proj/scripts/hooks/block-read-secrets.sh" ] || fail "S7: the other portable files were not copied"
echo "ok: S7 a symlink at a copy destination is refused, listed and never written through"

p8home="$work/p8-home"; mkdir -p "$p8home"
p8led="$work/p8-ledger"
p8out="$work/p8-outside"; mkdir -p "$p8out"
p8proj="$work/p8-proj"; mkdir -p "$p8proj/scripts" "$p8proj/inside-lanes"
ln -s "$p8out" "$p8proj/scripts/guardrails"
ln -s ../inside-lanes "$p8proj/scripts/harnesses"
set +e
out=$(HOME="$p8home" HIMMEL_PROVENANCE_DIR="$p8led" bash "$adopt" --profile core --scope project --target "$p8proj" 2>&1); rc=$?
set -e
[ -z "$(ls -A "$p8out")" ] || fail "S8: files were copied through a folder link to $p8out: $(ls -A "$p8out")"
[ -L "$p8proj/scripts/guardrails" ] || fail "S8: the folder link was replaced: $out"
[ "$rc" -ne 0 ] || fail "S8: adopt exited 0 although it refused copy destinations: $out"
grepq "$out" 'not replaced scripts/guardrails/lib.sh .*outside the target' || fail "S8: a file whose folder leads outside is not listed: $out"
[ "$(jq -sr '[.[]|select(.kind=="file" and (.path|contains("/guardrails/")))]|length' "$p8led/provenance.jsonl")" = "0" ] \
  || fail "S8: a refused copy was recorded"
[ -f "$p8proj/inside-lanes/registry.jq" ] || fail "S8: a folder link that stays inside the target must still be copied through: $out"
[ -f "$p8proj/scripts/hooks/block-read-secrets.sh" ] || fail "S8: the other portable files were not copied"
echo "ok: S8 a copy whose folder leads outside the target is refused and listed; a link that stays inside still works"

p11="$work/proj-outside-claude"; p11out="$work/p11-outside"; mkdir -p "$p11" "$p11out"
git -C "$p11" init -q
printf '{}\n' > "$p11out/settings.json"
ln -s "$p11out" "$p11/.claude"
if out=$(bash "$repo_root/scripts/adopt.sh" --profile core --scope project --target "$p11" 2>&1); then fail "S11: adopt into a .claude that leads outside reported success: $out"; fi
[ "$(cat "$p11out/settings.json")" = "{}" ] && [ "$(ls -A "$p11out")" = settings.json ] || fail "S11: adopt wrote through a .claude that leads outside: $out"
grepq "$out" 'leads outside the target' || fail "S11: the refusal does not say why: $out"
echo "ok: S11 a .claude folder that leads outside the target is refused before anything is written"

p9out="$work/p9-outside"; mkdir -p "$p9out"
p9proj="$work/p9-proj"; mkdir -p "$p9proj/scripts"
p9bin="$work/p9-bin"; mkdir -p "$p9bin"
# shellcheck disable=SC2016 # the stub's $1 and $@ must stay literal
printf '#!/bin/sh\ncase "$1" in */scripts/worktree.sh) [ -L "%s/scripts" ] || { mv "%s/scripts" "%s/scripts.moved" && ln -s "%s" "%s/scripts"; };; esac\nPATH="${PATH#*:}" exec cp "$@"\n' \
  "$p9proj" "$p9proj" "$p9proj" "$p9out" "$p9proj" > "$p9bin/cp"
chmod +x "$p9bin/cp"
set +e
out=$(PATH="$p9bin:$PATH" HOME="$p6home" HIMMEL_PROVENANCE_DIR="$work/p9-ledger" bash "$adopt" --profile core --scope project --target "$p9proj" 2>&1); rc=$?
set -e
[ -L "$p9proj/scripts" ] || fail "S9: the swap did not happen: $out"
[ -z "$(ls -A "$p9out")" ] || fail "S9: a copy followed a folder link that appeared after the check: $(ls -A "$p9out")"
echo "ok: S9 a folder swapped for a link during the copy receives nothing"

p4gate="$work/p4-gate"; mkdir -p "$p4gate/scripts/hooks"
HOME="$p4home" git -C "$p4gate" init -q
printf '#!/bin/sh\necho user-owned gate\n' > "$p4gate/scripts/hooks/check-commit-msg.sh"
p4gate_sha="$(prov_sha "$p4gate/scripts/hooks/check-commit-msg.sh")"
HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4led" PATH="$work/bin:$native_free_path" \
  bash "$adopt" --profile core --scope user --target "$p4gate" >/dev/null
row="$(prov_row "$p4led/provenance.jsonl" "$p4gate/scripts/hooks/check-commit-msg.sh")"
[ "$(jq -r '[.op,.class,.manifest_row,.pre.sha]|join(",")' <<< "$row")" = "replace,code,adopter-scripts,$p4gate_sha" ] \
  || fail "S4: user-scope gate copy over a user file must record a replace row: $row"
[ "$(prov_sha "$(jq -r '.pre.backup' <<< "$row")")" = "$p4gate_sha" ] \
  || fail "S4: the user-scope gate copy's backup is not the user's original bytes"
row="$(prov_row "$p4led/provenance.jsonl" "$p4gate/scripts/guardrails/lib.sh")"
[ "$(jq -r '[.op,.pre.state]|join(",")' <<< "$row")" = "create,absent" ] \
  || fail "S4: a fresh user-scope gate copy must be a create row: $row"
echo "ok: S4 user-scope gate copies record create + replace rows with a backup"

p4gh="$work/p4-gh"; mkdir -p "$p4gh"
HOME="$p4home" git -C "$p4gh" init -q
mkdir -p "$p4gh/.git/hooks"
printf '#!/bin/sh\necho adopter pre-commit\n' > "$p4gh/.git/hooks/pre-commit"; chmod +x "$p4gh/.git/hooks/pre-commit"
p4gh_sha="$(prov_sha "$p4gh/.git/hooks/pre-commit")"
p4ghled="$work/p4-gh-ledger"
HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4ghled" PATH="$work/bin:$native_free_path" \
  bash "$adopt" --profile core --scope project --target "$p4gh" >/dev/null
for h in commit-msg pre-push; do
  row="$(prov_row "$p4ghled/provenance.jsonl" "/.git/hooks/$h")"
  [ "$(jq -r '[.op,.pre.state,.manifest_row,.scope,.class]|join(",")' <<< "$row")" = "create,absent,git-hooks,project,code" ] \
    || fail "a fresh native $h hook must be a create row on git-hooks: $row"
done
row="$(prov_row "$p4ghled/provenance.jsonl" "/.git/hooks/pre-commit")"
[ "$(jq -r '[.op,.pre.sha,.manifest_row]|join(",")' <<< "$row")" = "replace,$p4gh_sha,git-hooks" ] \
  || fail "a native hook over the adopter's own must be a replace row naming its bytes: $row"
row="$(prov_row "$p4ghled/provenance.jsonl" "/.git/hooks/pre-commit.himmel-backup")"
[ "$(jq -r '[.op,.pre.state,.post.sha,.manifest_row]|join(",")' <<< "$row")" = "create,absent,$p4gh_sha,git-hook-backups" ] \
  || fail "the displaced hook's backup must be a create row on git-hook-backups: $row"
row="$(jq -c 'select(.kind=="tree" and (.path|endswith("/.git/hooks/himmel-payload")))' "$p4ghled/provenance.jsonl" | tail -n 1)"
[ "$(jq -r '[.op,.pre.state,.manifest_row]|join(",")' <<< "$row")" = "create,absent,git-hooks" ] \
  || fail "the shared-dir hook payload must be a tree create row: $row"
echo "ok: native git hooks, the displaced hook and the payload are ledger rows"

p4hdhome="$work/p4-hd-home"; mkdir -p "$p4hdhome/.claude"
printf '%s' '{"env":{"HANDOVER_DIR":"/some/operator/chosen/handovers"}}' > "$p4hdhome/.claude/settings.json"
HOME="$p4hdhome" HIMMEL_PROVENANCE_DIR="$p4led" bash "$adopt" --profile luna --scope user --luna-target "$work/p4-hd-vault" >/dev/null
row="$(jq -c 'select(.kind=="json-key" and .unit=="/env/HANDOVER_DIR")' "$p4led/provenance.jsonl" | tail -n 1)"
[ "$(jq -r '[.op,.preexisted,.pre.state,.scope,.manifest_row,.class]|join(",")' <<< "$row")" = "noop,true,present,user,user-settings,code" ] \
  || fail "S4: a skipped HANDOVER_DIR must be recorded as noop preexisted: $row"
[ "$(jq -r '.env.HANDOVER_DIR' "$p4hdhome/.claude/settings.json")" = "/some/operator/chosen/handovers" ] \
  || fail "S4: the recorded skip must not change the operator's HANDOVER_DIR"
echo "ok: S4 a preserved HANDOVER_DIR is recorded as noop preexisted"

pse="$work/p4-se"; mkdir -p "$pse"
for _run in 1 2; do HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4led" bash "$adopt" --profile luna --target "$pse" >/dev/null; done
se_n="$(jq '[.hooks.SessionEnd[]?.hooks[]? | select((.command // "") | test("scripts/hooks/end-session-wiki[.]sh"))] | length' "$pse/.claude/settings.local.json")"
[ "$se_n" = "1" ] || fail "sessionend_profile_luna_wired: want one SessionEnd entry in the local file after two luna installs, got $se_n"
[ "$(jq '[.hooks.SessionEnd[]?.hooks[]? | select((.command // "") | test("end-session-wiki"))] | length' "$pse/.claude/settings.json" 2>/dev/null || echo 0)" = "0" ] \
  || fail "sessionend_profile_luna_wired: the clone-path SessionEnd hook must stay out of the shared file"
[ "$(jq -r '.hooks.SessionEnd[0].hooks[0].timeout' "$pse/.claude/settings.local.json")" = "30" ] \
  || fail "sessionend_profile_luna_wired: the entry must carry timeout 30"
echo "ok: sessionend_profile_luna_wired"

psd="$work/p4-se-dry"; mkdir -p "$psd"
dry_out="$(HOME="$p4home" HIMMEL_PROVENANCE_DIR="$p4led" bash "$adopt" --profile luna --target "$psd" --dry-run 2>&1)" || true
grep -q '^DRY: .*SessionEnd' <<< "$dry_out" || fail "sessionend_dry_line: no DRY line names the SessionEnd hook: $dry_out"
[ ! -e "$psd/.claude/settings.json" ] || fail "sessionend_dry_line: a dry run wrote settings.json"
echo "ok: sessionend_dry_line"

echo "PASS"
