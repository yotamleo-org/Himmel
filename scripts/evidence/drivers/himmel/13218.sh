#!/usr/bin/env bash
# evidence: an outside issue create with a fresh "new" search record and no reproduction witness is refused by the guard (https://github.com/yotamleo-org/Himmel)
# verify: feature
# mutate: scripts/hooks/guard-outside-issue-create.sh::--need-action new --need-witness --title
# not-shown: that the recorded command was ever run, since a witness is a record of a claim by the session; gh is stubbed, and the HEAD sha is compared when the witness is recorded, not when the create is checked (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
tmp="$(mktemp -d "${TMPDIR:?}/ev-13218.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/work"
cat >"$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in "search issues" | "search prs") echo "[]" ;; *) exit 9 ;; esac
SH
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" HIMMEL_STATE_DIR="$tmp/state"
unset GH_REPO GH_HOST OUTSIDE_ISSUE_SEARCH_OK
bash "$repo/scripts/lib/outside-issue-search.sh" --repo pingdotgg/t3code --ticket TICKET-1 --query "browse URL rejected" --action new >/dev/null || fail "no search record"
payload=$(jq -cn --arg d "$tmp/work" '{tool_name:"Bash",tool_input:{command:"gh issue create -R pingdotgg/t3code -t \"browse URL rejected\""},cwd:$d}')
err=$(printf '%s' "$payload" | bash "$repo/scripts/hooks/guard-outside-issue-create.sh" 2>&1 >/dev/null)
rc=$?
case "$rc:$err" in
    2:*--witness*) echo "EVIDENCE-CLAIM holds" ;;
    *) fail "guard exit $rc for a create with no witness" ;;
esac
