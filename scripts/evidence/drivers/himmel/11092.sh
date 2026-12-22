#!/usr/bin/env bash
# evidence: The first-pass critic builds a dedicated review prompt for a Gemini model (with explicit permission to report zero findings) and for a Grok model (numbered imperatives and a citation re-check), instead of the generic open-model framing, while Claude, GPT and unknown models keep their own prompts.
# verify: feature
# mutate: scripts/cr/critic-first-pass.sh::echo gemini ;;
# not-shown: a live Gemini or Grok critic run, which needs the provider lanes and quota (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/cr/critic-first-pass.sh ] || fail "no critic script at this ref"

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
echo "EVIDENCE-CLAIM holds"
