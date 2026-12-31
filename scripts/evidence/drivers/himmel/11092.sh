#!/usr/bin/env bash
# evidence: Slice 1: the first-pass critic builds a dedicated review prompt for a Gemini model (with explicit permission to report zero findings) and for a Grok model (numbered imperatives and a citation re-check), while Claude, GPT and unknown models keep their own prompts. Slice 2: Cursor's superpowers entry pins the native version 7.0.2, check-plugin-drift.sh --harness-plugins reports it DRIFT against an installed 6.1.1 and CURRENT against 7.0.2, and the registry loader refuses an unknown plugins value. In artifact mode without a charter every reviewer family's prompt says it reads an artifact and none says it reads a unified diff, and the wider plugin table reports claude/ui-ux-pro-max DRIFT against an installed 2.13.0.
# verify: feature
# mutate: scripts/cr/critic-first-pass.sh::gemini_intro="$claude_intro"
# not-shown: a live Gemini or Grok critic run, which needs the provider lanes and quota (https://github.com/yotamleo-org/Himmel)
# not-shown: a live Cursor install and a real installed-versions record, which has no writer yet (https://cursor.com/docs)
# billed-exempt: hermetic Check 25 driver; prints critic prompts without sending them and reads descriptor data and a scratch record, with no network and no model call
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/cr/critic-first-pass.sh ] || fail "no critic script at this ref"
[ -f scripts/check-plugin-drift.sh ] || fail "no check-plugin-drift.sh at this ref"
[ -f scripts/harnesses/registry.jq ] || fail "no registry.jq at this ref"

scratch="$(mktemp -d "${TMPDIR:?}/ev-11092.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch" HIMMEL_POLICY_FOLLOWS_HOME=1

echo "== Slice 1: per-family critic prompts =="

diff_in='diff --git a/x.sh b/x.sh
--- a/x.sh
+++ b/x.sh
@@ -1,1 +1,2 @@
 echo a
+echo b'

pp() { printf '%s\n' "$diff_in" | bash scripts/cr/critic-first-pass.sh --model "$1" --print-prompt 2>/dev/null; }

round() {
    echo "$1. the family prompts"
    g="$(pp gemini-4-neon)"
    k="$(pp x-ai/grok-4.7)"
    c="$(pp claude-opus-5-5)"
    p="$(pp gpt-5.5)"
    o="$(pp some/unknown-model)"
    case "$g" in *"zero findings is a correct and complete answer"*) ;; *) fail "the Gemini prompt has no zero-finding permission" ;; esac
    case "$g" in *"reproduce precisely"*) fail "the Gemini prompt fell through to the open framing" ;; esac
    case "$k" in *"Drop any finding whose citation you cannot confirm"*) ;; *) fail "the Grok prompt has no citation re-check" ;; esac
    case "$k" in *"1. Read only the content"*) ;; *) fail "the Grok prompt has no numbered steps" ;; esac
    case "$k" in *"reproduce precisely"*) fail "the Grok prompt fell through to the open framing" ;; esac
    case "$c" in *"IMPORTANT:"*) ;; *) fail "the Claude prompt changed" ;; esac
    case "$p" in *"<task>"*) ;; *) fail "the GPT prompt changed" ;; esac
    case "$o" in *"reproduce precisely"*) ;; *) fail "the open prompt changed" ;; esac
    echo "   gemini, grok, claude, gpt and open prompts as expected"
}

round 1
round 2

echo "== Slice 2: harness plugin pins and drift =="

echo "3. the shipped cursor descriptor pins superpowers at the native version 7.0.2"
pin="$(jq -r '.plugins.superpowers' scripts/harnesses/cursor.json)" || fail "cannot read cursor.json"
pin="${pin/ @ / pin }"
echo "superpowers: $pin"
[ "$pin" = "native pin 7.0.2" ] || fail "cursor superpowers pin is not the native version 7.0.2"

drift() {
    printf '{"cursor":{"superpowers":"%s"}}\n' "$1" > "$scratch/installed.json"
    DRIFT_HARNESS_INSTALLED="$scratch/installed.json" bash scripts/check-plugin-drift.sh --harness-plugins > "$scratch/out.txt" 2>&1
    rc=$?
    grep 'cursor/superpowers' "$scratch/out.txt" | sed 's/ @ / pin /'
    echo "rc=$rc"
}

echo "4. installed 6.1.1 reports DRIFT (exit 2)"
drift 6.1.1
[ "$rc" = 2 ] || fail "installed 6.1.1 exited $rc, not 2"
grep -q 'cursor/superpowers: DRIFT.*7\.0\.2.*6\.1\.1' "$scratch/out.txt" || fail "no DRIFT line naming 7.0.2 and 6.1.1"

echo "5. installed 7.0.2 reports CURRENT and no drift"
drift 7.0.2
grep -q 'cursor/superpowers: CURRENT' "$scratch/out.txt" || fail "no CURRENT line for 7.0.2"
if grep -q 'cursor/superpowers: DRIFT' "$scratch/out.txt"; then fail "7.0.2 reported as drift"; fi

echo "6. the registry loader refuses an unknown plugins value"
mkdir "$scratch/h" || fail "no scratch descriptor directory"
for f in scripts/harnesses/*.json; do
    cp "$f" "$scratch/h/" || fail "cannot copy $f"
done
load() {
    local args=() f
    for f in "$scratch"/h/*.json; do args+=(--rawfile "${f##*/}" "$f"); done
    { jq -nc "${args[@]}" --arg out registry -f scripts/harnesses/registry.jq >/dev/null; } 2>&1
}
load > /dev/null || fail "the shipped descriptors do not load"
echo "shipped descriptors load"
jq '.plugins.superpowers = "mystery value"' "$scratch/h/cursor.json" > "$scratch/cursor.bad" || fail "cannot build the bad descriptor"
mv "$scratch/cursor.bad" "$scratch/h/cursor.json"
msg="$(load)"; rc=$?
echo "rc=$rc $(printf '%s' "$msg" | head -c 200)"
[ "$rc" != 0 ] || fail "registry.jq accepted the unknown plugins value"

echo "7. artifact mode without a charter: every family is told it reads an artifact"
for model in gemini-4-neon claude-opus-4-8 gpt-5.5 x-ai/grok-4.7 some/unknown-model; do
    prompt="$(printf '# Plan\n\nOne step.\n' | bash scripts/cr/critic-first-pass.sh --artifact-mode --model "$model" --slug s --print-prompt 2>/dev/null)" ||
        fail "no artifact prompt for $model"
    case "$prompt" in *"Review ONLY the unified diff"*) fail "$model is told it reads a diff" ;; esac
    case "$prompt" in *"Review ONLY the artifact"*) ;; *) fail "$model is not told it reads an artifact" ;; esac
done
echo "   all five families told they read an artifact"

echo "8. the wider table: installed ui-ux-pro-max 2.13.0 reads DRIFT"
printf '{"claude":{"ui-ux-pro-max":"2.13.0"}}\n' > "$scratch/installed.json"
DRIFT_HARNESS_INSTALLED="$scratch/installed.json" bash scripts/check-plugin-drift.sh --harness-plugins > "$scratch/out.txt" 2>&1
rc=$?
echo "rc=$rc"
grep -q 'claude/ui-ux-pro-max: DRIFT' "$scratch/out.txt" || fail "no DRIFT line for claude/ui-ux-pro-max"

echo "EVIDENCE-CLAIM holds"
