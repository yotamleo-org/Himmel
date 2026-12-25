#!/usr/bin/env bash
# Tests for handover/unrecorded-merges.sh: a copy in a temp tree with a stub gh and a stub t3-send.
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T=$(mktemp -d "${TMPDIR:-/tmp}/unrec.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" HANDOVER_DIR="$T/root" CP_STATE_DIR="$T/cp"
mkdir -p "$T/tree/scripts/handover" "$T/tree/scripts/t3" "$T/tree/scripts/lib" "$T/bin" "$HOME" "$HANDOVER_DIR/.locks/go" "$CP_STATE_DIR"
cp "$SRC/unrecorded-merges.sh" "$T/tree/scripts/handover/"
cp "$SRC"/../lib/*.sh "$T/tree/scripts/lib/"
cat >"$T/tree/scripts/t3/t3-send.sh" <<EOF
#!/usr/bin/env bash
[ ! -e "$T/send.fail" ] || exit 1
{ printf '%s ' "\$3"; cat; } >>"$T/sent"
EOF
cat >"$T/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
    'repo view'*) echo 'owner/repo main' ;;
    'pr list'*) echo "\$*" >>"$T/listed"; cat "$T/list.json" ;;
    *contents/scripts/ci/ci-trust-paths.txt*) printf '# list\n^scripts/hooks/\n' ;;
    *pulls/*/files*) [ ! -e "$T/files.fail" ] || exit 1; cat "$T/files" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
echo '{"v":1,"chiefs":{"c":{"nwo":"owner/repo","mode":"t3","primary":true,"state":"active","threadId":"chief-thread"}}}' >"$CP_STATE_DIR/chief-target.json"

A=$(printf 'a%.0s' $(seq 40)) B=$(printf 'b%.0s' $(seq 40))
merged() { printf '[{"number":1,"headRefOid":"%s","mergedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","changedFiles":1},{"number":2,"headRefOid":"%s","mergedAt":"2026-01-02T00:00:00Z","updatedAt":"2026-01-02T00:00:00Z","changedFiles":1}]\n' "$A" "$B" >"$T/list.json"; }
record() { printf 'pr=%s\nhead=%s\n%s' "$1" "$2" "${3:-}" >"$HANDOVER_DIR/.locks/go/$1.$2"; }
fresh() { rm -f "$T/sent" "$T/listed" "$T/send.fail" "$T/files.fail" "$CP_STATE_DIR/unrecorded-merges.state" "$HANDOVER_DIR"/.locks/go/*; merged; printf 'docs/a.md\t\n' >"$T/files"; }
FAIL=0
run() { out=$(bash "$T/tree/scripts/handover/unrecorded-merges.sh" "$@" 2>&1); rc=$?; }
want() { if [ "$rc" -eq "$1" ]; then return 0; fi; FAIL=1; echo "FAIL: $2: want rc $1, got $rc: $out" >&2; }
has() { grep -qF -- "$2" <<<"$1" || { FAIL=1; echo "FAIL: $3: no '$2' in: $1" >&2; }; }
sends() { local n=0; [ ! -e "$T/sent" ] || n=$(grep -c . "$T/sent"); [ "$n" -eq "$1" ] || { FAIL=1; echo "FAIL: $2: want $1 messages, got $n" >&2; }; }

fresh; record 1 "$A"; record 2 "$B"; run
want 0 "all recorded"; sends 0 "all recorded"

fresh; record 1 "$A"; record 2 "$A"; run
want 1 "no record for the merged head"; sends 1 "one miss"
has "$(cat "$T/sent")" "chief-thread Merge without a recorded approval: #2 in owner/repo" "one miss"
run; want 1 "second run still counts it"; sends 1 "second run repeats nothing"
has "$out" "1 without a recorded approval" "second run still counts it"
grep -qE 'merged:>=[0-9]{4}-[0-9]{2}-[0-9]{2}T' <<<"$(tail -n 1 "$T/listed")" || { FAIL=1; echo "FAIL: the second run does not list since a time" >&2; }

fresh; record 1 "$A"; record 2 "$B"; printf 'scripts/hooks/x.sh\t\n' >"$T/files"; run
want 1 "protected file without a judge line"; sends 2 "protected file without a judge line"
fresh; record 1 "$A" $'trust-reviewed=judge-1\n'; record 2 "$B" $'trust-reviewed=judge-1\n'; printf 'scripts/hooks/x.sh\t\n' >"$T/files"; run
want 0 "protected file with a judge line"
fresh; record 1 "$A"; record 2 "$B"; printf 'docs/a.md\tscripts/hooks/x.sh\n' >"$T/files"; run
want 1 "a rename out of a protected path"

fresh; record 1 "$A"; record 2 "$B"; : >"$T/files.fail"; run
want 2 "unreadable files"; has "$out" "not checked: #1" "unreadable files"
if grep -q '^cursor ' "$CP_STATE_DIR/unrecorded-merges.state" 2>/dev/null; then FAIL=1; echo "FAIL: unreadable files moved the cursor" >&2; fi

fresh; record 1 "$A"; : >"$T/send.fail"; run
want 2 "send fails"; has "$out" "not sent: #2" "send fails"
rm -f "$T/send.fail"; run; want 1 "sent on the next run"; sends 1 "sent on the next run"

fresh; record 1 "$A"; run --dry-run
want 1 "dry run"; sends 0 "dry run"
[ ! -e "$CP_STATE_DIR/unrecorded-merges.state" ] || { FAIL=1; echo "FAIL: a dry run wrote state" >&2; }

fresh; echo 'not json' >"$T/list.json"; run
want 2 "unreadable list"; has "$out" "NOT CHECKED" "unreadable list"

fresh; record 1 "$A" $'trust-reviewed=  \n'; record 2 "$B" $'trust-reviewed=judge-1\n'; printf 'scripts/hooks/x.sh\t\n' >"$T/files"; run
want 1 "a blank judge line"; sends 1 "a blank judge line"

fresh; record 1 "$A"; record 2 "$B"; echo 'cursor 2025-12-01T00:00:00Z' >"$CP_STATE_DIR/unrecorded-merges.state"; run --last 1
want 0 "a short --last"
grep -qxF 'cursor 2025-12-01T00:00:00Z' "$CP_STATE_DIR/unrecorded-merges.state" || { FAIL=1; echo "FAIL: a --last short of the backlog moved the cursor" >&2; }

fresh; printf '[%s]\n' "$(for i in 1 2 3 4; do printf '{"number":%s,"headRefOid":"%s","mergedAt":"2025-01-0%sT00:00:00Z","updatedAt":"2026-02-01T00:00:00Z","changedFiles":1},' "$i" "$A" "$i"; done | sed 's/,$//')" >"$T/list.json"; run --last 1
want 2 "old merges with fresh comments fill the list"; has "$out" "NOT CHECKED" "old merges with fresh comments fill the list"

fresh; record 1 "$A"; record 2 "$B"; echo 'cursor 2025-12-01T10:00:00Z' >"$CP_STATE_DIR/unrecorded-merges.state"; run
has "$(tail -n 1 "$T/listed")" "merged:>=2025-12-01T09:00:00Z" "the list starts an hour before the cursor"

fresh; record 1 "$A"; record 2 "$B"; echo 'cursor 2026-01-02T00:30:00Z' >"$CP_STATE_DIR/unrecorded-merges.state"; run --last 1
grep -qxF 'cursor 2026-01-02T00:30:00Z' "$CP_STATE_DIR/unrecorded-merges.state" || { FAIL=1; echo "FAIL: a --last inside the overlap moved the cursor" >&2; }

fresh; echo 'cursor broken' >"$CP_STATE_DIR/unrecorded-merges.state"; run --last 2
want 2 "a broken cursor with --last"; sends 0 "a broken cursor sends nothing"

fresh; run --last 251
want 2 "--last over the search limit"; has "$out" "at most 250" "--last over the search limit"

if ! command -v flock >/dev/null 2>&1 || ! command -v timeout >/dev/null 2>&1; then echo "SKIP: the lock case needs flock and timeout"; fi
if command -v flock >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
    fresh; record 1 "$A"; record 2 "$B"
    exec 8>"$CP_STATE_DIR/unrecorded-merges.state.lock"; flock -n 8 || { FAIL=1; echo "FAIL: cannot take the lock" >&2; }
    out=$(timeout 5 bash "$T/tree/scripts/handover/unrecorded-merges.sh" 2>&1); rc=$?
    want 124 "a second run waits while one holds the lock"; sends 0 "a second run waits"
    exec 8>&-
fi

[ "$FAIL" -eq 0 ] && echo "PASS: unrecorded-merges"
exit "$FAIL"
