#!/usr/bin/env bash
# evidence: With Python available and Node missing, price-hooks returns success, tells the user how to retry and leaves both hook files unchanged.
# verify: fix
# mutate: scripts/lib/graphify-bin.sh::graphify hook pricing SKIPPED -- node not found
# not-shown: adoption, normal Node pricing and glossary checks (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/hermetic-path.sh || exit 2
work="${TMPDIR:?}/pricing-$$"
mkdir -m 700 "$work" || exit 2
trap 'rm -rf "$work"' EXIT
build_hermetic_bin "$work/bin" dirname python3 || exit 2
mkdir "$work/.claude" "$work/.codex" || exit 2
echo '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"graphify hook-check"}]}]}}' > "$work/original" || exit 2
for file in .claude/settings.json .codex/hooks.json; do
  cp "$work/original" "$work/$file" || exit 2
done

PATH="$work/bin" python3 --version || exit 2
echo "Running price-hooks with python3 available and no Node"
out=$(PATH="$work/bin" HOME="$work" FNM_DIR="$work/fnm" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$work/nvm" \
  bash scripts/lib/graphify-bin.sh price-hooks "$work" 2>&1) || fail "price-hooks returned an error"
echo "price-hooks returned 0"
for file in .claude/settings.json .codex/hooks.json; do
  cmp -s "$work/original" "$work/$file" || fail "$file changed"
  echo "$file unchanged"
done
[[ "$out" == *WARNING*'node not found'* ]] || fail "missing Node warning"
printf -v retry 'bash scripts/lib/graphify-bin.sh price-hooks %q' "$work"
[[ "$out" == *"$retry"* ]] || fail "missing retry command for the original project"
echo "The warning names missing Node and gives the price-hooks retry command"
echo "EVIDENCE-CLAIM holds"
