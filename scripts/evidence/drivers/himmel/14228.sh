#!/usr/bin/env bash
# verify: refactor
# mutate: .codex/codex-hook-adapter.sh::case "$out" in *permissionDecision*
# evidence: Five quiet Codex checks run and leave one log row within the helper limits.
# not-shown: A live Codex session, the checks inside it and a system-wide process trace.
set -uo pipefail
umask 077
exec 2>/dev/null
cd "${EVIDENCE_REPO:-.}" || exit 2
unset RUN_HOOK_CHAIN_RUN_LOG RUN_HOOK_CHAIN_SKIP_LOG
work="$(mktemp -d "${TMPDIR:?}/starter.XXXXXX")" || exit 2 # prim-ok: private recorder scratch
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/.codex" "$work/scripts/hooks" "$work/.claude/logs" || exit 2
cp .codex/run-hook.sh .codex/codex-hook-adapter.sh "$work/.codex/" || exit 2

cat > "$work/counter" <<'COUNTER' || exit 2
#!/bin/sh
name=${0##*/}
printf '%s\n' "$name" >> "${0%/*}/counts" || exit 3
PATH=${PATH#*:}
export PATH
exec "$name" "$@"
COUNTER
chmod +x "$work/counter" || exit 2
for helper in date grep jq od tr dirname mkdir tee cat; do
  command -v "$helper" >/dev/null || exit 2
  ln -s "$work/counter" "$work/bin/$helper" || exit 2
done
cat > "$work/scripts/hooks/quiet.sh" <<'QUIET' || exit 2
IFS= read -r line || :
[ -n "$line" ] || exit 3
printf x >> "$CLAUDE_PROJECT_DIR/ran"
QUIET

call='{"hook_event_name":"PreToolUse","tool_use_id":"example","tool_name":"Bash"}'
PATH="$work/bin:$PATH" bash "$work/.codex/run-hook.sh" --sandbox \
  quiet.sh+quiet.sh+quiet.sh+quiet.sh+quiet.sh <<< "$call" > "$work/out" 2>&1 || exit 2
[ ! -s "$work/out" ] && [ "$(cat "$work/ran")" = xxxxx ] || exit 2
jq -se 'length == 1 and (.[0] | .exit == 0 and .origin == "production" and
  (.members | length == 5 and all(.outcome == "allow")))' "$work/.claude/logs/hook-runs.jsonl" >/dev/null || exit 2
printf '%s\n' 'Five checks ran and one row was logged.'

limit=0
if [ "${BASH_VERSINFO[0]}" -lt 5 ]; then limit=7; fi
awk -v clocks="$limit" '
  { n[$0]++ }
  END {
    if (!n["jq"] || !n["od"]) exit 2
    printf "Started jq %d, date %d, grep %d, other helpers %d\n",
      n["jq"], n["date"], n["grep"], NR - n["jq"] - n["date"] - n["grep"]
    if (n["jq"] > 2 || n["cat"] > 1 || n["date"] > clocks ||
        n["od"] > 1 || n["tee"] > 1 || n["grep"] || n["tr"] ||
        n["dirname"] || n["mkdir"]) exit 3
  }' "$work/bin/counts"
case "$?" in
  0) echo 'EVIDENCE-CLAIM holds' ;;
  3) echo 'EVIDENCE-CLAIM fails: too many helper starts for five quiet checks'; exit 1 ;;
  *) exit 2 ;;
esac
